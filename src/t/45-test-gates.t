#!/usr/bin/perl
#
# The test harness's own gates: the strict-pty mode (CCFE_REQUIRE_PTY=1 turns a
# skip for lack of a pty into a failure) and the log-warnings gate
# (CCFE::Test::LogGate).  A gate nobody tests can rot into a pass-everything
# stub, so these check that each one fails when it should.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/lib";
use File::Temp qw(tempdir);
use Test::More tests => 41;

use CCFE::Test::Env;
use CCFE::Test::LogGate;
use CCFE::Test::Pty;

my $dir = tempdir( CLEANUP => 1 );

# Run perl code in a child with a pty-less helper (ptmx pointed at nothing);
# return (exit status, combined output).
sub child {
    my ( $strict, $code ) = @_;
    my $out = "$dir/out.$$";
    my $pid = fork();
    die "fork: $!" unless defined $pid;
    if ( !$pid ) {
        if ($strict) { $ENV{CCFE_REQUIRE_PTY} = 1 }
        else         { delete $ENV{CCFE_REQUIRE_PTY} }
        open( STDOUT, '>', $out ) or exit 99;
        open( STDERR, '>&', \*STDOUT ) or exit 99;
        exec( $^X, "-I$Bin/lib", '-e', $code ) or exit 98;
    }
    waitpid( $pid, 0 );
    my $status = $? >> 8;
    my $text = do { local ( @ARGV, $/ ) = $out; <> } // '';
    return ( $status, $text );
}

my $nopty = '$CCFE::Test::Pty::PTMX = "/nonexistent/ptmx"; ';

# --- require_pty ---------------------------------------------------------
my $plan = 'use CCFE::Test::Pty; ' . $nopty
  . 'CCFE::Test::Pty->require_pty; use Test::More; plan tests => 1; ok(1);';

my ( $st, $txt ) = child( 0, $plan );
is( $st, 0, 'no pty, lenient: the file exits 0' );
like( $txt, qr/^1\.\.0 # SKIP no Linux pseudo-terminal/m,
    '  ... and reports a skip' );

( $st, $txt ) = child( 1, $plan );
isnt( $st, 0, 'no pty, CCFE_REQUIRE_PTY=1: the file fails' );
like( $txt, qr/^not ok 1 - pty required/m, '  ... with a failing test' );
unlike( $txt, qr/SKIP/, '  ... and no skip' );

# --- skip_reason (SKIP blocks inside a planned test) ---------------------
my $sr = 'use CCFE::Test::Pty; ' . $nopty
  . 'my $w = CCFE::Test::Pty->skip_reason; print "reason=$w\n";';
( $st, $txt ) = child( 0, $sr );
like( $txt, qr/^reason=no Linux pseudo-terminal/m,
    'skip_reason names the cause when lenient' );
( $st, $txt ) = child( 1, $sr );
isnt( $st, 0, 'skip_reason dies under CCFE_REQUIRE_PTY=1' );
like( $txt, qr/pty required/, '  ... saying why' );

# With a pty (or without one but outside strict mode) nothing is reported.
SKIP: {
    skip( 'no pty on this host', 1 ) unless CCFE::Test::Pty->available;
    ( $st, $txt ) = child( 1, 'use CCFE::Test::Pty; '
          . 'print "ok=", ( defined CCFE::Test::Pty->skip_reason ? 0 : 1 ), "\n";' );
    like( $txt, qr/^ok=1/m, 'skip_reason is undef when a pty is available' );
}
# --- the child terminal type is fixed -------------------------------------
SKIP: {
    skip( 'no pty on this host', 1 ) unless CCFE::Test::Pty->available;
    local $ENV{TERM} = 'screen.xterm-256color';
    my $pty = CCFE::Test::Pty->spawn( 80, 24, 'sh', '-c', 'echo TERM_IS=$TERM' );
    $pty->pump(0.5);
    like( $pty->screen, qr/TERM_IS=xterm\b/,
        'the child TERM does not follow the caller\'s TERM' );
    $pty->wait(2);
}

# --- LogGate ----------------------------------------------------------------
my $logdir = "$dir/inst/log";
mkdir "$dir/inst" or die $!;
mkdir $logdir     or die $!;
my $user = ( getpwuid($>) )[0];
my $logf = "$logdir/$user.log";

my @nolog = CCFE::Test::LogGate->warnings_in("$dir/inst");
ok( @nolog == 1 && $nolog[0] =~ /no ccfe log at/,
    'no log file: reported, so the check cannot pass without reading a log' );

open( my $fh, '>', $logf ) or die $!;
print {$fh} "menu choice: OPEN\nstarted action true\n";
close($fh);
is_deeply( [ CCFE::Test::LogGate->warnings_in("$dir/inst") ],
    [], 'an ordinary log holds no warnings' );

open( $fh, '>>', $logf ) or die $!;
print {$fh} "Use of uninitialized value \$x in concatenation (.) or string at /x/ccfe.pl line 42.\n";
print {$fh} "Argument \"abc\" isn't numeric in addition (+) at /x/ccfe.pl line 7.\n";
close($fh);
is( scalar( () = CCFE::Test::LogGate->warnings_in("$dir/inst") ),
    2, 'planted warnings are found (by prefix)' );
is( scalar( () = CCFE::Test::LogGate->warnings_in($logf) ),
    2, '  ... and by log file path' );

# The known-warnings list is empty: nothing is excused.
is( scalar( keys %CCFE::Test::LogGate::KNOWN ),
    0, 'the LogGate known-warnings list is empty' );

# The mechanism still works for a test that lists a warning locally: a known
# warning does not fail a test; an unlisted one does.
my $prev = "Use of uninitialized value \$prev_wdir in concatenation (.) or string";
open( $fh, '>>', $logf ) or die $!;
print {$fh} "$prev at /x/ccfe.pl line 9.\n";
close($fh);
is( scalar( () = CCFE::Test::LogGate->warnings_in($logf) ),
    3, 'an unlisted warning is reported' );
{
    local $CCFE::Test::LogGate::KNOWN{$prev} = 'listed for this check only';
    is( scalar( () = CCFE::Test::LogGate->warnings_in($logf) ),
        2, 'a known, listed warning is not reported (the unlisted ones still are)' );
}

# A warning with no known prefix is found by perl's location suffix alone.
open( $fh, '>>', $logf ) or die $!;
print {$fh} "Odd number of elements in anonymous hash at /x/ccfe.pl line 4904.\n";
close($fh);
is( scalar( () = CCFE::Test::LogGate->warnings_in($logf) ),
    4, 'a warning recognised only by its "at FILE line N." suffix is found' );

# Loading the helper moves HOME and the XDG dirs into a private temp tree.
# The screen text expands REP (CSI n b), which newer ncurses uses for runs.
is( ( bless { buf => "a-\e[4b x\e[b|" }, 'CCFE::Test::Pty' )->screen,
    'a----- xx|', 'the pty screen expands a REP sequence into the repeated characters' );

like( $ENV{HOME}, qr{/ccfe-test-home-}, 'the pty helper isolates HOME' );
like( $ENV{XDG_CONFIG_HOME}, qr{^\Q$ENV{HOME}\E/}, '  ... and the XDG config dir' );

# --- strict mode covers every environment skip ----------------------------
# A file that would skip for any reason other than a module that is optional by
# design fails under CCFE_REQUIRE_PTY=1; the same file skips otherwise.
for my $why (
    'Curses not installed',
    'no installer',
    'install failed: boom',
    'no mouse support in this Curses',
    'running as root (write checks are meaningless)',
    'no seq(1)',
  )
{
    my $code = 'use CCFE::Test::Env; use Test::More; plan skip_all => q{' . $why . '}; ok(1);';
    ( $st, $txt ) = child( 0, $code );
    like( $txt, qr/^1\.\.0 # SKIP \Q$why\E/m, "lenient: '$why' skips" );
    ( $st, $txt ) = child( 1, $code );
    ok( $st != 0 && $txt =~ /^not ok 1 - skip refused.*\Q$why\E/m && $txt !~ /SKIP/,
        "strict: '$why' fails the file" );
}

# The optional module stays a skip, and the TAP line says so.
{
    my $code = 'use CCFE::Test::Env; use Test::More tests => 1; '
      . 'SKIP: { skip( q{Text::CharWidth not installed}, 1 ); }';
    ( $st, $txt ) = child( 1, $code );
    is( $st, 0, 'strict: a missing Text::CharWidth still skips (optional by design)' );
    like( $txt, qr/^ok 1 # skip Text::CharWidth not installed/m, '  ... and says so on the TAP line' );

    $code = 'use CCFE::Test::Env; use Test::More tests => 1; '
      . 'SKIP: { skip( q{something else missing}, 1 ); }';
    ( $st, $txt ) = child( 1, $code );
    isnt( $st, 0, 'strict: any other skip inside a SKIP block fails' );
    like( $txt, qr/^not ok 1 - skip refused/m, '  ... as a failing test' );
    ( $st, $txt ) = child( 0, $code );
    is( $st, 0, 'lenient: the same SKIP block skips' );
}

# --- every test that runs ccfe has the hermetic HOME -----------------------
ok( CCFE::Test::Env::hermetic(), 'this test runs with the private HOME' );
{
    my $real = $ENV{HOME};
    ( $st, $txt ) = child( 0, 'use CCFE::Test::Env; print "H=$ENV{HOME} C=$ENV{XDG_CONFIG_HOME}\n";' );
    like( $txt, qr{^H=\S*/ccfe-test-home-\S+ C=\S*/ccfe-test-home-\S+/\.config$}m,
        'a test without a pty gets the private HOME from CCFE::Test::Env' );
}
{
    my @bare;
    opendir( my $dh, $Bin ) or die "opendir $Bin: $!";
    for my $name ( sort grep { /\.t$/ } readdir $dh ) {
        next if $name eq '45-test-gates.t';
        open( my $in, '<', "$Bin/$name" ) or die "read $name: $!";
        my $src = do { local $/; <$in> };
        close $in;
        $src =~ s/^\s*#.*$//mg;
        my $runs_ccfe = $src =~ m{install\.sh|ccfe-build|ccfe-login|require\s+"[^"]*ccfe\.pl"|do\s+"[^"]*ccfe\.pl"};
        next unless $runs_ccfe;
        push @bare, $name unless $src =~ /CCFE::Test::(?:Env|Pty)/;
    }
    closedir $dh;
    is_deeply( \@bare, [], 'every test file that runs ccfe loads CCFE::Test::Env or ::Pty (hermetic HOME)' );
}
