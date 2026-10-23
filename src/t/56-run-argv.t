#!/usr/bin/perl
#
# run(argv): -- a program run without a shell, output browser kept.
#
# Every hostile case here is one a shell would act on (command substitution,
# `;`, globbing, variable expansion) and argv execution must not: a marker
# file a shell would create stays absent, and each argument arrives as exactly
# one bracketed word.  The last case keeps plain run: on the shell.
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
my $mark = "$prefix/MARK";

sub put {
    my ( $name, $text ) = @_;
    open( my $fh, '>', "$objs/$name" ) or die "write $name: $!";
    print {$fh} $text;
    close($fh);
}

sub menu {
    my ( $name, $action ) = @_;
    put( "$name.menu", "title { $name }\nitem {\n  id = T\n  descr = go\n  action = $action\n}\n" );
}

menu( 'subst',  qq{run(argv): printf '[%s]\\n' "\$(touch $mark-subst)" "`touch $mark-bt`"} );
menu( 'words',  qq{run(argv): printf '[%s]\\n' "a b" 'c;d' "q\\"r" \$HOME *} );
menu( 'semi',   qq{run(argv): printf '[%s]\\n' x ';' touch $mark-semi} );
menu( 'miss',   qq{run(argv): ccfe-no-such-prog x ; touch $mark-miss} );
menu( 'unbal',  qq{run(argv): touch $mark-unbal ; echo 'x} );
menu( 'shell',  qq{run: printf 'shell[%s]\\n' \$((1+2))} );
menu( 'confirm', qq{run(argv,confirm): printf '[%s]\\n' confirmed} );

# A field value with shell metacharacters and no blanks: one argument for argv,
# a command for a shell.
put( 'field.form', <<"FORM" );
title { field }
field {
  id      = ARG
  len     = 40
  type    = STRING
  default = const:x;touch\${IFS}$mark-field
  label   = Arg
}
action { run(argv): printf '[%s]\\n' %{ARG} }
FORM

# A field value with blanks and both quote characters: still one argument.
put( 'spaced.form', <<"FORM" );
title { spaced }
field {
  id      = ARG
  len     = 40
  type    = STRING
  default = const:web 01 "a b" it's
  label   = Arg
}
action { run(argv): printf '[%s]\\n' %{ARG} }
FORM

sub drive {
    my ( $name, @keys ) = @_;
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", $name );
    $p->pump(1.2);
    $p->send("\r");
    $p->pump(1.3);
    my $scr = $p->screen;
    $p->send("\e");
    $p->pump(0.3);
    $p->send("\e");
    $p->pump(0.3);
    return $scr;
}

plan tests => 24;

my $scr = drive('subst');
like( $scr, qr/\[\$\(touch \Q$mark\E-subst\)\]/, 'command substitution text arrives as one literal argument' );
like( $scr, qr/\[`touch \Q$mark\E-bt`\]/,        '  so does the backtick form' );
ok( !-e "$mark-subst" && !-e "$mark-bt", '  no shell ran the substitution (marker absent)' );

$scr = drive('words');
like( $scr, qr/\[a b\]/,   'double-quoted blank stays one argument' );
like( $scr, qr/\[c;d\]/,   '  a semicolon inside an argument is data' );
like( $scr, qr/\[q"r\]/,   '  an escaped quote is kept' );
like( $scr, qr/\[\$HOME\]/, '  $HOME is not expanded' );
like( $scr, qr/\[\*\]/,    '  * is not globbed' );

$scr = drive('semi');
like( $scr, qr/\[;\]/, 'a bare ; is an argument' );
ok( !-e "$mark-semi", '  and no second command ran (marker absent)' );

$scr = drive('field');
like( $scr, qr/\[x;touch\$\{IFS\}\Q$mark\E-field\]/, 'a hostile field value is exactly one argument' );
ok( !-e "$mark-field", '  no shell ran it (marker absent)' );

$scr = drive('spaced');
like( $scr, qr/\[web 01 "a b" it's\]/, 'a field value with blanks and quotes is exactly one argument' );
unlike( $scr, qr/\[web\]|\[01\]|\[a\]/, '  and is not split into words' );
is( scalar( () = $scr =~ /\[web 01 "a b" it's\]/g ), 1, '  there is exactly one bracketed argument' );

$scr = drive('miss');
like( $scr, qr/not found or not executable.*ccfe-no-such-prog/is, 'a missing program gives the not-found message' );
ok( !-e "$mark-miss", '  and no shell ran the rest (marker absent)' );
like( $scr, qr/ES=127/, '  status 127' );

$scr = drive('unbal');
like( $scr, qr/ES=127/, 'unbalanced quotes: error, status 127' );
ok( !-e "$mark-unbal", '  no shell ran (marker absent)' );

$scr = drive('shell');
like( $scr, qr/shell\[3\]/, 'plain run: still goes through the shell' );

{
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'confirm' );
    $p->pump(1.2);
    $p->send("\r");         # activate -> confirm list
    $p->pump(0.6);
    $p->send("\r");         # default answer is No
    $p->pump(0.8);
    unlike( $p->screen, qr/\[confirmed\]/, 'argv combines with confirm: No runs nothing' );
    $p->send("\r");         # again
    $p->pump(0.6);
    $p->send("\eOB");       # down to Yes
    $p->pump(0.3);
    $p->send("\r");
    $p->pump(1.2);
    like( $p->screen, qr/\[confirmed\]/, '  Yes runs it, through argv' );
    $p->send("\e");
    $p->pump(0.3);
    $p->send("\e");
    $p->pump(0.3);
}

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
