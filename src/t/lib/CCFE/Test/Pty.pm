package CCFE::Test::Pty;

# Minimal, dependency-free pseudo-terminal driver for the CCFE test suite.
#
# CCFE is a full-screen curses program: it will not initialise unless stdin
# and stdout are a real terminal, so it cannot be exercised end-to-end with
# ordinary pipes.  The usual answer (IO::Pty / Expect) is not available in
# this build -- the whole point of v1.60 was to drop to "standard packages
# only" -- so this helper opens a Linux pty itself using nothing but core
# POSIX and the /dev/ptmx ioctls.
#
# It is deliberately Linux-specific (the ioctl request numbers below are the
# Linux/glibc values).  t/03-tty-smoke.t skips itself on other platforms or
# if /dev/ptmx is missing (e.g. a build sandbox with no devpts).
#
# Usage:
#     my $pty = CCFE::Test::Pty->spawn(80, 24, @argv);
#     $pty->pump(1.0);          # read whatever the child paints
#     $pty->send("q");          # send keystrokes
#     my ($exit, $signal) = $pty->wait;
#     my $screen = $pty->screen;   # captured output, escape codes stripped
#
# Only core modules are used (POSIX, IO::Handle, Time::HiRes -- all core).

use strict;
use warnings;
use Carp qw(croak);
use File::Temp qw(tempdir);
use POSIX qw(setsid dup2 _exit);
use Time::HiRes qw(time sleep);

# Linux ioctl request numbers.
use constant {    ## no critic (ValuesAndExpressions::ProhibitConstantPragma)
    TIOCSPTLCK => 0x40045431,    # lock/unlock the pty slave
    TIOCGPTN   => 0x80045430,    # get the pty number
    TIOCSWINSZ => 0x5414,        # set window size
};

# Hermetic home.  Loading this helper points HOME and the XDG base directories
# at a private temp tree for the rest of the test process, so the program under
# test never reads the developer's real ~/.config/ccfe or writes to
# ~/.local/share/ccfe, and tests running side by side (prove -j) cannot share
# per-user state.  A test that wants its own HOME just sets $ENV{HOME} after
# loading this module.  CCFE_TEST_REAL_HOME=1 turns this off.
our $HOME;
unless ( $ENV{CCFE_TEST_REAL_HOME} ) {
    $HOME = tempdir( 'ccfe-test-home-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    @ENV{qw(HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME XDG_STATE_HOME)} =    ## no critic (Variables::RequireLocalizedPunctuationVars)
      ( $HOME, "$HOME/.config", "$HOME/.local/share", "$HOME/.cache",
        "$HOME/.local/state" );
}

# The TERM the child sees.  Fixed (never inherited from the caller's
# environment: a developer's screen.xterm-256color or tmux-256color changes
# the mouse and key sequences ncurses expects).  A test that needs another
# terminal type sets it explicitly:  local $CCFE::Test::Pty::TERM = 'vt100';
our $TERM = 'xterm';

# Device paths probed by available(); package variables so the strict-mode
# check can be demonstrated against a missing ptmx.
our $PTMX     = '/dev/ptmx';
our $PTS_DIR  = '/dev/pts';

# Is a pty even possible here?
sub available {
    return ( $^O eq 'linux' && -e $PTMX && -d $PTS_DIR ) ? 1 : 0;
}

# Why a pty is not available, or undef when it is.
sub unavailable_reason {
    return if available();
    return 'no Linux pseudo-terminal';
}

# Strict mode: CCFE_REQUIRE_PTY=1 (set by `make check`) turns every skip for
# lack of a pty into a failure, so a green gate never means "skipped quietly".
sub strict {
    return ( $ENV{CCFE_REQUIRE_PTY} // '' ) =~ /^(?:1|yes|true)$/i ? 1 : 0;
}

# The one place that decides what "no pty" means.  Call it at the top of a
# test file, before the plan:
#     use CCFE::Test::Pty;
#     CCFE::Test::Pty->require_pty;
# Without a pty the file skips; under CCFE_REQUIRE_PTY=1 it fails instead.
sub require_pty {
    my ($class) = @_;
    my $why = unavailable_reason() or return 1;
    require Test::More;
    if ( strict() ) {
        Test::More::plan( tests => 1 );
        Test::More::fail("pty required (CCFE_REQUIRE_PTY=1) but unavailable: $why");
        exit 1;
    }
    Test::More::plan( skip_all => $why );
    return 0;
}

# For a SKIP block inside a test that has already planned: returns the skip
# reason when a pty is missing, or undef when one is.  Under strict mode a
# missing pty is a hard failure (die), never a skip.
#     SKIP: { my $why = CCFE::Test::Pty->skip_reason; skip( $why, 3 ) if $why; ... }
sub skip_reason {
    my $why = unavailable_reason() or return;
    croak "pty required (CCFE_REQUIRE_PTY=1) but unavailable: $why\n"
      if strict();
    return $why;
}

sub spawn {
    my ( $class, $cols, $rows, @argv ) = @_;

    # The master handle lives as long as the object.
    open( my $master, '+<', $PTMX ) or croak "open $PTMX: $!";    ## no critic (InputOutput::RequireBriefOpen)
    $master->autoflush(1);

    my $unlock = pack( 'i', 0 );
    ioctl( $master, TIOCSPTLCK, $unlock ) or croak "unlock pty: $!";

    my $nbuf = pack( 'i', 0 );
    ioctl( $master, TIOCGPTN, $nbuf ) or croak "get pty number: $!";
    my $slave_path = "$PTS_DIR/" . unpack( 'i', $nbuf );

    my $winsize = pack( 'S4', $rows, $cols, 0, 0 );
    ioctl( $master, TIOCSWINSZ, $winsize );    # best-effort

    my $pid = fork();
    croak "fork: $!" unless defined $pid;

    if ( $pid == 0 ) {
        # Child: become a session leader so the slave becomes our
        # controlling terminal, wire it to the three standard handles,
        # and exec the program under test.
        setsid();
        # dup2'd onto 0/1/2 for the exec.
        open( my $slave, '+<', $slave_path ) or _exit(126);    ## no critic (InputOutput::RequireBriefOpen)
        dup2( fileno($slave), 0 );
        dup2( fileno($slave), 1 );
        dup2( fileno($slave), 2 );
        local $ENV{TERM} = $TERM;
        exec(@argv) or _exit(127);
    }

    return bless {
        master => $master,
        pid    => $pid,
        buf    => '',
        reaped => 0,
        status => undef,
    }, $class;
}

# Read everything the child emits for up to $secs seconds, accumulating it.
sub pump {
    my ( $self, $secs ) = @_;
    my $fd  = fileno( $self->{master} );
    my $end = time + $secs;
    while ( time < $end ) {
        my $rin = '';
        vec( $rin, $fd, 1 ) = 1;
        my $nfound = select( my $rout = $rin, undef, undef, 0.2 );
        next unless $nfound && vec( $rout, $fd, 1 );
        my $chunk;
        my $r = sysread( $self->{master}, $chunk, 65536 );
        last if !defined $r || $r == 0;    # EOF: child closed the pty
        $self->{buf} .= $chunk;
    }
    return $self;
}

sub send {    ## no critic (Subroutines::ProhibitBuiltinHomonyms)
    my ( $self, $bytes ) = @_;
    syswrite( $self->{master}, $bytes );
    return $self;
}

# Resize the terminal: set a new window size and signal the child.  Changing
# the pty size makes the kernel send SIGWINCH to the slave's foreground group;
# we also send it explicitly for good measure.  ncurses turns that into a
# KEY_RESIZE on the next read.
sub resize {
    my ( $self, $cols, $rows ) = @_;
    my $winsize = pack( 'S4', $rows, $cols, 0, 0 );
    ioctl( $self->{master}, TIOCSWINSZ, $winsize );
    kill 'WINCH', $self->{pid};
    return $self;
}

# Reap the child (if it has exited) and return (exit_code, signal).
# Sends SIGKILL as a backstop if it is still alive after a grace period.
sub wait {    ## no critic (Subroutines::ProhibitBuiltinHomonyms)
    my ( $self, $grace ) = @_;
    return @{ $self->{status} } if $self->{reaped};
    $grace = defined $grace ? $grace : 3;

    my $end = time + $grace;
    my $gone;
    while ( time < $end ) {
        $gone = waitpid( $self->{pid}, POSIX::WNOHANG() );
        last if $gone == $self->{pid} || $gone == -1;
        sleep 0.1;
    }
    if ( !$gone || ( $gone != $self->{pid} && $gone != -1 ) ) {
        kill 'KILL', $self->{pid};
        waitpid( $self->{pid}, 0 );
    }

    my $st     = $?;
    my $signal = $st & 127;
    my $exit   = $st >> 8;
    $self->{reaped} = 1;
    $self->{status} = [ $exit, $signal ];
    return ( $exit, $signal );
}

# Captured output with terminal escape sequences and control characters
# stripped, for readable substring assertions.
sub screen {
    my ($self) = @_;
    my $s = $self->{buf};
    $s =~ s/\x1b\[[0-9;?]*[ -\/]*[\@-~]//g;    # CSI sequences
    $s =~ s/\x1b[()][A-B0-2]//g;               # charset selection
    $s =~ s/\x1b[=>]//g;                        # keypad mode
    $s =~ s/\x1b\][^\x07]*\x07//g;              # OSC ... BEL
    $s =~ s/[\x00-\x08\x0b-\x1f\x7f]//g;        # remaining control chars (keep \n,\t)
    return $s;
}

# Raw, unfiltered capture.
sub raw {
    my ($self) = @_;
    return $self->{buf};
}

sub DESTROY {
    my ($self) = @_;
    return if $self->{reaped};
    kill 'KILL', $self->{pid} if $self->{pid};
    waitpid( $self->{pid}, POSIX::WNOHANG() ) if $self->{pid};
    return;
}

1;
