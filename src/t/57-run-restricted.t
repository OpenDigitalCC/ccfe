#!/usr/bin/perl
#
# run: under restricted mode never reaches a shell.
#
# Under `restricted = yes` every run: (with or without the argv option) is
# executed as argv, and only if the first word is allowlisted.  A command that
# needs a shell (`;`, `&&`, a pipe) is refused with the restricted message, as
# is a program that is not allowlisted; a command-type list_cmd follows the
# same rule.  The child PATH has no `.` and no HOME entry.  The marker file a
# shell would create is checked in every refusal.
#
# Set-up follows t/47: the installed tree stands in for a root-owned one and is
# made read-only, because restricted mode reads only trusted configuration and
# objects.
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
plan skip_all => 'running as root (trust checks are meaningless)' if $> == 0;

my $prefix = tempdir( CLEANUP => 1 );
my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install failed: $log" unless $? == 0 && -x "$prefix/bin/ccfe";

END {
    system( 'chmod', '-R', 'u+w', $prefix ) if defined $prefix;
}

my $objs = "$prefix/share/ccfe/objects/ccfe";
my $mdir = tempdir( CLEANUP => 1 );    # where a shell would drop its marker
my $mark = "$mdir/MARK";

sub put {
    my ( $file, $text ) = @_;
    open( my $fh, '>', $file ) or die "write $file: $!";
    print {$fh} $text;
    close($fh);
}

append( "$prefix/etc/ccfe.conf", <<'CONF' );
global {
  restricted = yes
  restricted_allow = echo
  restricted_allow = printenv
  restricted_allow = printf
}
CONF

# Appended to the installed configuration: it carries the key bindings.
sub append {
    my ( $file, $text ) = @_;
    open( my $fh, '>>', $file ) or die "append $file: $!";
    print {$fh} $text;
    close($fh);
}

sub menu {
    my ( $name, $action ) = @_;
    put( "$objs/$name.menu", "title { $name }\nitem {\n  id = T\n  descr = go\n  action = $action\n}\n" );
}

menu( 'plain',   'run: echo plain-ok' );
menu( 'argv',    'run(argv): echo argv-ok' );
menu( 'chain',   "run: echo SHELL-REACHED; touch $mark-chain" );
menu( 'chainv',  "run(argv): echo SHELL-REACHED; touch $mark-chainv" );
menu( 'amp',     "run: echo SHELL-REACHED && touch $mark-amp" );
menu( 'pipe',    'run: echo SHELL-REACHED | cat' );
menu( 'subst',   "run: echo \$(touch $mark-subst)" );
menu( 'denied',  'run: id -u' );
menu( 'abs',     'run: /usr/bin/id -u' );
menu( 'rel',     'run: ./echo SHELL-REACHED' );
menu( 'unbal',   "run: echo 'x ; touch $mark-unbal" );
menu( 'path',    'run: printenv PATH' );

put( "$objs/lcok.form", <<'FORM' );
title { list ok }
field {
  id       = PICK
  len      = 24
  type     = STRING
  list_cmd = command:single-val:printf '%s\n' list-one list-two
  label    = Pick (F2)
}
action { run:echo done }
FORM

put( "$objs/lcbad.form", <<"FORM" );
title { list bad }
field {
  id       = PICK
  len      = 24
  type     = STRING
  list_cmd = command:single-val:echo SHELL-REACHED; touch $mark-lc
  label    = Pick (F2)
}
action { run:echo done }
FORM

system( 'chmod', '-R', 'a-w', "$prefix/etc", "$prefix/share/ccfe/objects" );

plan tests => 25;

sub drive {
    my ($name) = @_;
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", $name );
    $p->pump(1.2);
    $p->send("\r");
    $p->pump(1.3);
    my $scr = $p->screen;
    $p->send("\r");    # dismiss any pop-up
    $p->pump(0.3);
    $p->send(" ");
    $p->pump(0.3);
    $p->send("\e");
    $p->pump(0.3);
    $p->send("\e");
    $p->pump(0.3);
    return $scr;
}

my $refused = qr/not permitted here/;

my $scr = drive('plain');
like( $scr, qr/plain-ok.*ES=0/s, 'run: of an allowlisted program runs' );
unlike( $scr, $refused, '  and is not refused' );

$scr = drive('argv');
like( $scr, qr/argv-ok.*ES=0/s, 'run(argv): of an allowlisted program runs' );

for my $c (qw(chain amp)) {
    $scr = drive($c);
    like( $scr, $refused, "$c: a command needing a shell is refused" );
    ok( !-e "$mark-$c", "  no shell ran (marker absent)" );
}

$scr = drive('chainv');
ok( !-e "$mark-chainv", 'run(argv) under -R: a ; is a literal argument (marker absent)' );
like( $scr, qr/SHELL-REACHED; touch/, '  echoed back as data' );

$scr = drive('pipe');
like( $scr, $refused, 'pipe: refused' );
unlike( $scr, qr/SHELL-REACHED/, '  and nothing was run' );

$scr = drive('subst');
ok( !-e "$mark-subst", '$(...) never reaches a shell (marker absent)' );

$scr = drive('denied');
like( $scr, $refused, 'run: of a program that is not allowlisted is refused' );
unlike( $scr, qr/Status: Ok|ES=0/, '  and does not run' );

$scr = drive('abs');
like( $scr, $refused, 'an absolute path to a non-allowlisted program is refused' );

$scr = drive('rel');
like( $scr, $refused, './echo (look-alike of an allowlisted name) is refused' );
unlike( $scr, qr/SHELL-REACHED/, '  and nothing was run' );

$scr = drive('unbal');
ok( !-e "$mark-unbal", 'unbalanced quotes: no shell ran (marker absent)' );
unlike( $scr, qr/ES=0/, '  and it did not run' );

$scr = drive('path');
if ( $scr =~ /Interrupt(\S+?)Ok/ ) {
    my @dirs = split /:/, $1;
    ok( !grep( { !m{^/} } @dirs ), 'child PATH has no relative entry (no ".")' )
      or diag("PATH=$1");
    my $home = $ENV{HOME};
    ok( !grep( { $_ eq $home or index( $_, "$home/" ) == 0 } @dirs ), 'child PATH has no HOME entry' )
      or diag("PATH=$1");
}
else {
    fail('child PATH was printed') for 1 .. 2;
    diag($scr);
}

# list_cmd of type command:
{
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'lcok' );
    $p->pump(1.3);
    $p->send("\eOQ");    # F2 = list
    $p->pump(1.5);
    like( $p->screen, qr/list-one.*list-two/s, 'restricted list_cmd of an allowlisted program works' );
    $p->send("\e");
    $p->pump(0.3);
    $p->send("\e");
    $p->pump(0.3);
}
{
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'lcbad' );
    $p->pump(1.3);
    $p->send("\eOQ");
    $p->pump(1.2);
    my $s = $p->screen;
    ok( !-e "$mark-lc", 'restricted list_cmd with a shell construct: no shell ran (marker absent)' );
    unlike( $s, qr/SHELL-REACHED/, '  nothing was listed' );
    $p->send("\r");
    $p->pump(0.3);
    $p->send("\e");
    $p->pump(0.3);
    $p->send("\e");
    $p->pump(0.3);
}

system( 'chmod', '-R', 'u+w', "$prefix/etc", "$prefix/share/ccfe/objects" );
CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
