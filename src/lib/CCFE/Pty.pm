package CCFE::Pty;

# Start a program on a Linux pseudo-terminal, with core modules only.
#
# ccfe-web runs the curses program on one of these: the program sees a real
# terminal, and the web server holds the other end.  The ioctl numbers are the
# Linux ones; available() says whether a pty can be had here.

use v5.36;
use Fcntl qw(F_GETFD F_SETFD FD_CLOEXEC);
use POSIX ();

our $VERSION = '3.1';

my $TIOCSPTLCK = 0x40045431;    # lock/unlock the pty slave
my $TIOCGPTN   = 0x80045430;    # get the pty number
my $TIOCSWINSZ = 0x5414;        # set the window size

our $PTMX    = '/dev/ptmx';
our $PTS_DIR = '/dev/pts';

sub available () {
    return ( $^O eq 'linux' and -e $PTMX and -d $PTS_DIR ) ? 1 : 0;
}

# spawn( cols => N, rows => N, env => \%extra, keep => [ FH, ... ],
#        argv => [ PROG, ARGS ] )
# Returns ( $master, $pid ), or dies with the reason.  The handles in `keep`
# stay open in the child; everything else Perl opened is closed by exec.
sub spawn (%opt) {
    my @argv = @{ $opt{argv} // [] };
    die "no program to start\n" unless @argv;

    open( my $master, '+<', $PTMX ) or die "open $PTMX: $!\n";    ## no critic (InputOutput::RequireBriefOpen)
    binmode $master;
    my $unlock = pack( 'i', 0 );
    ioctl( $master, $TIOCSPTLCK, $unlock ) or die "unlock pty: $!\n";
    my $nbuf = pack( 'i', 0 );
    ioctl( $master, $TIOCGPTN, $nbuf ) or die "pty number: $!\n";
    my $slave_path = "$PTS_DIR/" . unpack( 'i', $nbuf );
    resize( $master, $opt{cols} // 80, $opt{rows} // 24 );

    my $pid = fork();
    die "fork: $!\n" unless defined $pid;
    if ( $pid == 0 ) {

        # The child: a new session, so the slave becomes its terminal.
        POSIX::setsid();
        $SIG{$_} = 'DEFAULT' for qw(PIPE INT TERM HUP);               ## no critic (Variables::RequireLocalizedPunctuationVars)
        open( my $slave, '+<', $slave_path ) or POSIX::_exit(126);    ## no critic (InputOutput::RequireBriefOpen)
        POSIX::dup2( fileno($slave), $_ ) for 0 .. 2;
        for my $fh ( @{ $opt{keep} // [] } ) {
            my $flags = fcntl( $fh, F_GETFD, 0 ) // 0;
            fcntl( $fh, F_SETFD, $flags & ~FD_CLOEXEC );
        }
        my %env = %{ $opt{env} // {} };
        $ENV{$_} = $env{$_} for keys %env;                            ## no critic (Variables::RequireLocalizedPunctuationVars)
        exec { $argv[0] } @argv or POSIX::_exit(127);
    }
    return ( $master, $pid );
}

# Set the terminal size.  The kernel signals the program in the foreground.
sub resize ( $master, $cols, $rows ) {
    my $size = pack( 'S4', $rows, $cols, 0, 0 );
    return ioctl( $master, $TIOCSWINSZ, $size );
}

1;

__END__

=head1 NAME

CCFE::Pty - start a program on a pseudo-terminal

=head1 SYNOPSIS

    use CCFE::Pty;
    my ( $master, $pid ) = CCFE::Pty::spawn(
        cols => 100,
        rows => 30,
        env  => { TERM => 'xterm-256color' },
        argv => [ '/usr/bin/ccfe' ],
    );
    CCFE::Pty::resize( $master, 120, 40 );

=head1 DESCRIPTION

Opens a Linux pseudo-terminal through F</dev/ptmx> and starts a program on it
as the leader of a new session. Core modules only.

=head1 FUNCTIONS

=head2 available

True when a pseudo-terminal can be opened on this system.

=head2 spawn

Starts C<argv> on a new pseudo-terminal of C<cols> by C<rows>, with the C<env>
entries added to the environment and the C<keep> handles left open. Returns
the master handle and the process id.

=head2 resize

Sets the size of the terminal behind a master handle.

=head1 SEE ALSO

L<ccfe(1)>

=cut
