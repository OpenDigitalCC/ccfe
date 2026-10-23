#!/usr/bin/perl
#
# The %{...} substitution sites in ccfe.pl, driven end to end through a pty.
#
# Everything here that passed before CCFE::Subst existed pins the behaviour
# that must not change: option= formatting (plain, = style, quoted,
# multi-word), BOOLEAN / NULLBOOLEAN, ignore_unchgd, %{ARGVn}, and the
# form-to-form call.  The cases marked FIX describe what the shared engine
# changed: text typed into an argument or a field is never expanded a second
# time, %{*} is replaced everywhere, a field value with spaces stays one
# argument when one form calls another, and the CCFE_FIELD_* variables of an
# earlier form do not survive into a later form.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/lib";
use File::Temp qw(tempdir);
use Test::More;

my $src = "$Bin/..";

use CCFE::Test::Pty;
use CCFE::Test::LogGate;
CCFE::Test::Pty->require_pty;
plan skip_all => 'Curses not installed' unless eval { require Curses; 1 };
plan skip_all => 'no installer'         unless -f "$src/install.sh";

my $prefix = tempdir( CLEANUP => 1 );
my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install failed: $log" unless $? == 0 && -x "$prefix/bin/ccfe";

my $objs = "$prefix/share/ccfe/objects/ccfe";

sub put {
    my ( $name, $text ) = @_;
    open( my $fh, '>', "$objs/$name" ) or die "write $name: $!";
    print {$fh} $text;
    close($fh);
}

# One form exercising every way a field value is formatted into an action.
put( 'fmt.form', <<'FORM' );
title { Format test }
field {
  id      = A
  len     = 20
  type    = STRING
  default = const:hello
  option  = -a
  label   = Plain
}
field {
  id      = B
  len     = 20
  type    = STRING
  default = const:x y
  option  = --b=
  label   = Multi
}
field {
  id      = C
  len     = 20
  type    = STRING
  default = const:p q
  option  = -c"
  label   = Quoted
}
field {
  id            = E
  len           = 20
  type          = STRING
  default       = const:keep
  option        = -e
  ignore_unchgd = YES
  label         = Ignored
}
field {
  id      = K
  type    = BOOLEAN
  default = const:YES
  option  = -k,-K
  label   = Bool
}
field {
  id      = N
  type    = NULLBOOLEAN
  default = const:YES
  option  = --n
  label   = Nullbool
}
field {
  id      = P
  len     = 20
  type    = STRING
  default = const:%{Q}
  label   = Looks like a placeholder
}
field {
  id      = Q
  len     = 20
  type    = STRING
  default = const:qq
  label   = Real
}
action { run:echo F1=[%{A}] F2=[%{B}] F3=[%{C}] F4=[%{E}]; echo F5=[%{K}] F6=[%{N}] F7=[%{P}] F8=[%{ZZ}] }
FORM

# Called through a menu item with the literal argument %{NAME}.
put( 'argform.form', <<'FORM' );
title { Argument test }
init { command: echo SEEDED=arg-%{ARGV1}-%{ARGV2}- }
field {
  id      = NAME
  len     = 20
  type    = STRING
  default = const:world
  label   = Name
}
field {
  id      = SEEDED
  len     = 30
  type    = STRING
  label   = Seeded by init
}
action { run:echo A1=[%{ARGV1}] A2=[%{ARGV2}]; echo ALL=[%{*}] AGAIN=[%{*}] }
FORM

put( 'argcall.menu', <<'MENU' );
title { Argument caller }
item {
  id     = GO
  descr  = Call with a placeholder argument
  action = form:argform %{NAME}
}
MENU

# Form-to-form call: a value with spaces is one argument.
put( 'chain.form', <<'FORM' );
title { Chain test }
field {
  id      = V
  len     = 20
  type    = STRING
  default = const:two words
  label   = Value
}
field {
  id      = W
  len     = 20
  type    = STRING
  default = const:last
  label   = Other
}
action { form:chainee %{V} %{W} }
FORM
put( 'chainee.form', <<'FORM' );
title { Chain callee }
field {
  id      = Z
  len     = 20
  type    = STRING
  default = const:z
  label   = Z
}
action { run:echo C1=[%{ARGV1}] C2=[%{ARGV2}] C3=[%{ARGV3}] }
FORM

# CCFE_FIELD_* of one form must not be visible in the next form.
put( 'enva.form', <<'FORM' );
title { Env first }
field {
  id      = HOST
  len     = 20
  type    = STRING
  default = const:alpha
  label   = Host
}
action { run:echo FIRST=$CCFE_FIELD_HOST }
FORM
put( 'envb.form', <<'FORM' );
title { Env second }
field {
  id      = PORT
  len     = 20
  type    = STRING
  default = const:22
  label   = Port
}
action { run:echo SECOND=[${CCFE_FIELD_HOST-unset}] PORT=[$CCFE_FIELD_PORT] }
FORM
put( 'envmenu.menu', <<'MENU' );
title { Env menu }
item {
  id     = ONE
  descr  = First
  action = form:enva
}
item {
  id     = TWO
  descr  = Second
  action = form:envb
}
MENU

plan tests => 20;

sub leave {
    my ($p) = @_;
    for ( 1 .. 3 ) { $p->send("\e"); $p->pump(0.2); }
}

# ---- option / quote / boolean / ignore_unchgd formatting -----------------
{
    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'fmt' );
    $pty->pump(1.3);
    $pty->send("\r");
    $pty->pump(1.5);
    my $s = $pty->screen;
    like( $s, qr/F1=\[ -a hello\]/,     'option: plain value gets " -a value"' );
    like( $s, qr/F2=\[ --b=x y\]/, '  a value with blanks is one value (the shell removes the quotes)' );
    like( $s, qr/F3=\[ -c p q\]/,
        '  a legacy trailing quote on the option is dropped; the value is quoted anyway' );
    like( $s, qr/F4=\[\]/,              '  ignore_unchgd: unchanged field gives nothing' );
    like( $s, qr/F5=\[ -k\]/,           '  BOOLEAN YES gives the first option' );
    like( $s, qr/F6=\[ --n y\]/,        '  NULLBOOLEAN YES gives "option y"' );
    like( $s, qr/F7=\[%\{Q\}\]/,
        'FIX: a field value that looks like %{Q} is not expanded a second time' );
    like( $s, qr/F8=\[%\{ZZ\}\]/, '  an unknown id is left as written' );
    leave($pty);
}

# ---- ARGV and %{*} --------------------------------------------------------
{
    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'argcall' );
    $pty->pump(1.3);
    $pty->send("\r");    # open argform with the literal argument %{NAME}
    $pty->pump(1.3);
    like( $pty->screen, qr/arg-%\{NAME\}-/,
        'init gets the argument (and an unmatched %{ARGV2} is removed)' );
    $pty->send("\r");    # submit
    $pty->pump(1.5);
    my $s = $pty->screen;
    like( $s, qr/A1=\[%\{NAME\}\]/,
        'FIX: an argument typed as %{NAME} is not expanded by the field pass' );
    like( $s, qr/A2=\[\]/,        '  an unmatched %{ARGVn} is removed' );
    like( $s, qr/ALL=\[ world arg-%\{NAME\}--\]/, '  %{*} expands to every field, formatted' );
    like( $s, qr/AGAIN=\[ world arg-%\{NAME\}--\]/, 'FIX: %{*} is replaced at every occurrence' );
    leave($pty);
}

# ---- form calls form ------------------------------------------------------
{
    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'chain' );
    $pty->pump(1.3);
    $pty->send("\r");    # submit: calls chainee
    $pty->pump(1.3);
    $pty->send("\r");    # submit chainee
    $pty->pump(1.5);
    my $s = $pty->screen;
    like( $s, qr/C1=\[two words\]/,
        'FIX: a value with spaces stays one argument for the called form' );
    like( $s, qr/C2=\[last\]/, '  the next value is the next argument' );
    like( $s, qr/C3=\[\]/,     '  and there is no third' );
    leave($pty);
}

# ---- CCFE_FIELD_* does not outlive its form -------------------------------
{
    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'envmenu' );
    $pty->pump(1.3);
    $pty->send("\r");    # first item: enva
    $pty->pump(1.3);
    $pty->send("\r");    # submit
    $pty->pump(1.3);
    like( $pty->screen, qr/FIRST=alpha/, 'a form action sees its own CCFE_FIELD_HOST' );
    $pty->send("\e");    # leave the output
    $pty->pump(0.3);
    $pty->send("\e");    # leave the form -> back to the menu
    $pty->pump(0.5);
    $pty->send("\eOB");  # down to the second item
    $pty->pump(0.3);
    $pty->send("\r");
    $pty->pump(1.3);
    $pty->send("\r");    # submit envb
    $pty->pump(1.5);
    my $s = $pty->screen;
    like( $s, qr/SECOND=\[unset\]/,
        'FIX: the next form does not see the earlier form\'s CCFE_FIELD_HOST' );
    like( $s, qr/PORT=\[22\]/, '  and sees its own field' );
    leave($pty);
}

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
