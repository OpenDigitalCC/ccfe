#!/usr/bin/perl
#
# A field value never breaks out of the command it is substituted into.
#
# %{ID} and %{ARGVn} become ONE safely quoted shell word, in a form action, an
# init command, a list_cmd (a dependent pick-list) and a form called with an
# argument; %r{ID} is the raw form for an author who passes shell syntax on
# purpose; and a config variable name typed as a value reaches the command as
# typed.  Each command here is printf '<%s>' (or a list_cmd that prints one
# line), so the screen shows exactly how many arguments arrived.  The hostile
# value tries to run `touch $CCFE_T_M`; the marker file proves whether it did.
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

my $marker = "$prefix/PWNED";
$ENV{CCFE_T_M} = $marker;    ## no critic (Variables::RequireLocalizedPunctuationVars)

open( my $cf, '>>', "$prefix/etc/ccfe.conf" ) or plan skip_all => "conf: $!";
print {$cf} "\nvariables {\n  LEAK = leaked-variable\n}\n";
close($cf);

my $objs = "$prefix/share/ccfe/objects/ccfe";

sub put {
    my ( $name, $text ) = @_;
    open( my $fh, '>', "$objs/$name" ) or die "write $name: $!";
    print {$fh} $text;
    close($fh);
}

# The hostile text: blank, quote, command separator, command substitution,
# backtick, double quote, backslash, pipe, ampersand.
my $evil = q{a b';touch $CCFE_T_M;$(touch $CCFE_T_M)`x"y\\z|&};

# action{}: plain, option, multi-value, raw, and a config variable name.
put( 'hostile.form', <<"FORM" );
title { Hostile action }
field {
  id      = H
  len     = 70
  type    = STRING
  default = const:$evil
  label   = Plain
}
field {
  id      = N
  len     = 30
  type    = STRING
  default = const:it's -x
  option  = --name=
  label   = Option
}
field {
  id       = M
  len      = 30
  type     = STRING
  default  = const:p q
  list_cmd = command:multi-val:echo p q
  option   = -m
  label    = Multi
}
field {
  id      = R
  len     = 30
  type    = STRING
  default = const:r1 r2
  label   = Raw
}
field {
  id      = J
  len     = 30
  type    = STRING
  default = const:ok;touch \$CCFE_T_M
  label   = Joined
}
field {
  id      = E
  len     = 30
  type    = STRING
  default = const:
  label   = Empty
}
field {
  id      = V
  len     = 30
  type    = STRING
  default = const:\$LEAK
  label   = Variable
}
action { run:printf '<%s>\\n' %{H}; printf '[%s]\\n' %{N}; printf '(%s)\\n' %{M}; printf '{%s}\\n' %r{R}; printf '~%s~\\n' %{J}; printf '#%s#\\n' %{E}; printf '=%s=\\n' %{V} \$LEAK }
FORM

# init{} and %{ARGVn}: the argument is hostile text without blanks.
my $arg = q{x;touch${IFS}$CCFE_T_M;y};
put( 'argform.form', <<'FORM' );
title { Hostile argument }
init { command: echo SEEDED=[%{ARGV1}] }
field {
  id      = SEEDED
  len     = 70
  type    = STRING
  label   = Seeded by init
}
action { run:printf '<%s>\n' %{ARGV1} }
FORM
put( 'argcall.menu', <<"MENU" );
title { Argument caller }
item {
  id     = GO
  descr  = Call with a hostile argument
  action = form:argform $arg
}
MENU

# list_cmd: a dependent pick-list; the second field's command gets the first
# field's hostile value.
put( 'dep.form', <<"FORM" );
title { Dependent list }
field {
  id      = SEED
  len     = 70
  type    = STRING
  default = const:x y;touch \$CCFE_T_M
  label   = Seed
}
field {
  id       = PICK
  len      = 40
  type     = STRING
  list_cmd = command:single-val:printf 'got<%s>\\n' %{SEED}
  label    = Pick (F2)
}
action { run:echo done }
FORM

plan tests => 15;

sub leave {
    my ($p) = @_;
    for ( 1 .. 3 ) { $p->send("\e"); $p->pump(0.2); }
}

# ---- action{} -------------------------------------------------------------
{
    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'hostile' );
    $pty->pump(1.3);
    $pty->send("\r");
    $pty->pump(1.6);
    my $s = $pty->screen;
    like( $s, qr/\Q<$evil>\E/,
        'action: a hostile value reaches the command as exactly one argument' );
    like( $s, qr/\[--name=it's -x\]/,
        '  an option field: the option literal, the value one word' );
    like( $s, qr/\(-m\)\s*\(p\)\s*\(-m\)\s*\(q\)/,
        '  a multi-value field gives the option and one word per value' );
    like( $s, qr/\{r1\}\{r2\}/, '  %r{ID} is raw: the shell splits it' );
    like( $s, qr/~ok;touch \$CCFE_T_M~/, '  a value with ; is one word' );
    like( $s, qr/#\s*#/,        '  an empty value is one empty argument' );
    like( $s, qr/=\$LEAK=/,
        '  a field value naming a config variable reaches the command as typed' );
    like( $s, qr/=leaked-variable=/,
        '  while the same name in the template is still expanded' );
    leave($pty);
}
ok( !-e $marker, '  no command in a value ran' );

# ---- init{} and ARGV ------------------------------------------------------
{
    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'argcall' );
    $pty->pump(1.3);
    $pty->send("\r");
    $pty->pump(1.5);
    like( $pty->screen, qr/Seeded by init.*?:\s*\[\Q$arg\E\]/s,
        'init: a hostile argument is one word for the init command' );
    $pty->send("\r");
    $pty->pump(1.6);
    like( $pty->screen, qr/<\Q$arg\E>/,
        'ARGV: the action gets the hostile argument as one word' );
    leave($pty);
}
ok( !-e $marker, '  no command in an argument ran' );

# ---- list_cmd -------------------------------------------------------------
{
    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'dep' );
    $pty->pump(1.3);
    $pty->send("\eOB");    # to PICK
    $pty->pump(0.4);
    $pty->send("\eOQ");    # F2: runs the list_cmd
    $pty->pump(1.0);
    like( $pty->screen, qr/\Qgot<x y;touch \E\$CCFE_T_M>/,
        'list_cmd: a hostile value of another field is one argument' );
    leave($pty);
}
ok( !-e $marker, '  no command in a list_cmd value ran' );

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
