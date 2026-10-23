#!/usr/bin/perl
#
# Child exit status and output capture, end to end.
#
# The status line of the output browser must show the child's real status:
# its exit code, or 128+N with the signal named when signal N killed it, even
# when the child closes its output and exits later.  The line count must
# include a final line that is false in Perl ("0").  A form init command is
# judged by its own status, not the previous command's.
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

sub write_file {
    my ( $name, $text ) = @_;
    open( my $fh, '>', "$objs/$name" ) or plan skip_all => "write $name: $!";
    print {$fh} $text;
    close($fh);
    return;
}

# One single-item menu per case: run the action, return the settled screen.
sub run_case {
    my ( $name, $action, $wait ) = @_;
    write_file( "$name.menu", "title { $name }\nitem {\n  id = X\n"
          . "  descr = go\n  action = $action\n}\n" );
    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", $name );
    $pty->pump(1.0);
    $pty->send("\r");
    $pty->pump( $wait // 1.2 );
    my $scr = $pty->screen;
    $pty->send("\e");    # leave browser
    $pty->pump(0.2);
    $pty->send("\e");    # leave menu
    $pty->pump(0.2);
    return $scr;
}

plan tests => 17;

my $scr = run_case( 'exit3', q{run:sh -c 'exit 3'} );
like( $scr, qr/FAILED\s+\[ES=3\]/, 'exit 3 is reported as ES=3, FAILED' );
unlike( $scr, qr/SIGNAL/, '  ... and not as a signal' );

$scr = run_case( 'kill9', q{run:kill -9 $$} );
like( $scr, qr/\[ES=137\]/, 'a child killed by SIGKILL is ES=137' );
like( $scr, qr/SIGNAL 9\b/, '  ... and the status line names the signal' );

$scr = run_case( 'kill15', q{run:kill -15 $$} );
like( $scr, qr/\[ES=143\]/, 'a child killed by SIGTERM is ES=143' );
like( $scr, qr/SIGNAL 15\b/, '  ... and the status line names the signal' );

$scr = run_case( 'closeout', q{run:exec >&- 2>&-; sleep 1; exit 3}, 2.5 );
like( $scr, qr/\[ES=3\]/, 'a child that closes its output then exits 3 is ES=3' );

$scr = run_case( 'okrun', q{run:true} );
like( $scr, qr/Ok\s+\[ES=0\]/i, 'a clean exit is Ok, ES=0' );

$scr = run_case( 'zero', q{run:printf 0} );
like( $scr, qr/stdout:\s*1\b/, 'output "0" without newline counts as 1 line' );

$scr = run_case( 'azero', q{run:printf 'a\n0'} );
like( $scr, qr/stdout:\s*2\b/, 'output "a" then "0" counts as 2 lines' );

$scr = run_case( 'errzero', q{run:printf 0 >&2} );
like( $scr, qr/stderr:\s*1\b/, 'stderr "0" without newline counts as 1 line' );

# ---- init sees its own status ---------------------------------------------
write_file( 'initfail.form', <<'FORM' );
title { Init fail }
field {
  id    = X
  len   = 4
  type  = STRING
  label = Yfield
}
init { command:exit 2 }
action { run:true }
FORM
write_file( 'initpass.form', <<'FORM' );
title { Init pass }
field {
  id    = X
  len   = 4
  type  = STRING
  label = Xfield
}
init { command:printf 'X=v\n' }
action { run:true }
FORM
write_file( 'initmix.menu', <<'MENU' );
title { Init mix }
item {
  id = A
  descr = failrun
  action = run:sh -c 'exit 3'
}
item {
  id = B
  descr = passform
  action = form:initpass
}
item {
  id = C
  descr = failform
  action = form:initfail
}
MENU
my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'initmix' );
$pty->pump(1.0);
$pty->send("\r");    # failing run first: leaves status 3 behind
$pty->pump(1.2);
$pty->send("\e");
$pty->pump(0.4);
$pty->send("\eOB");
$pty->send("\r");    # form whose init succeeds
$pty->pump(1.2);
like( $pty->screen, qr/Xfield/,
    'init that succeeds opens the form after an earlier failed run' );
$pty->send("\e");
$pty->pump(0.4);
$pty->send("\eOB");
$pty->send("\r");    # form whose init exits 2
$pty->pump(1.2);
unlike( $pty->screen, qr/Yfield/, 'init that exits non-zero does not open the form' );
$pty->send("\e");
$pty->pump(0.3);
$pty->send("\e");
$pty->pump(0.3);

# ---- Ctrl-C stops the child, and the browser says so ------------------------
write_file( 'intr.menu', "title { intr }\nitem {\n  id = X\n  descr = go\n"
      . "  action = run:echo started; sleep 30\n}\n" );
my $ip = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'intr' );
$ip->pump(1.0);
$ip->send("\r");
$ip->pump(1.0);
$ip->send("\cC");
$ip->pump(1.5);
my $iscr = $ip->screen;
like( $iscr, qr/execution interrupted by SIGINT/, 'Ctrl-C interrupts a running command' );
# The terminal's Ctrl-C reaches the child's process group as SIGINT at the same
# moment ccfe sends it SIGTERM.  Which one ends the shell first depends on
# timing (under load the shell can finish on the SIGINT its `sleep` died of
# before ccfe's handler runs), so either death is a correct report.
like( $iscr, qr/SIGNAL (?:15\b.*\[ES=143\]|2\b.*\[ES=130\])/,
    '  ... and its status is the signal death (SIGTERM, or the SIGINT it raced)' )
  or diag("screen after Ctrl-C:\n$iscr");
like( $iscr, qr/stdout:\s*1\b/, '  ... output printed before the interrupt is kept' );
$ip->send("\e");
$ip->pump(0.2);
$ip->send("\e");
$ip->pump(0.2);

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
