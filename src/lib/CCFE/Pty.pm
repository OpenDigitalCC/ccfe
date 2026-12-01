package CCFE::Pty;

# Start a program on a Linux pseudo-terminal, with core modules only.
#
# ccfe-web runs the curses program on one of these: the program sees a real
# terminal, and the web server holds the other end.  The ioctl numbers are the
# Linux ones; available() says whether a pty can be had here.

use v5.36;
use Fcntl   qw(F_GETFD F_SETFD FD_CLOEXEC);
use POSIX   ();
use English qw(-no_match_vars);

our $VERSION = '3.2';

my $TIOCSPTLCK = 0x40045431;    # lock/unlock the pty slave
my $TIOCGPTN   = 0x80045430;    # get the pty number
my $TIOCSWINSZ = 0x5414;        # set the window size

our $PTMX    = '/dev/ptmx';
our $PTS_DIR = '/dev/pts';

sub available () {
    return ( $^O eq 'linux' and -e $PTMX and -d $PTS_DIR ) ? 1 : 0;
}

# spawn( cols => N, rows => N, env => \%extra, keep => [ FH, ... ],
#        argv => [ PROG, ARGS ], user => ACCOUNT )
# With `user` (root only) the program runs as that account: its user, group
# and groups, its home, and an environment with nothing of root's in it.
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

    # Running the program as another account (root only): the account is
    # looked up here, before the fork, so that a missing one is an error
    # with a reason.
    my $as = defined $opt{user} ? account( $opt{user} ) : undef;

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
        become( $as, $slave_path ) if $as;
        my %env = %{ $opt{env} // {} };
        $ENV{$_} = $env{$_} for keys %env;                            ## no critic (Variables::RequireLocalizedPunctuationVars)
        exec { $argv[0] } @argv or POSIX::_exit(127);
    }
    return ( $master, $pid );
}

# What is needed to run a program as an account: its ids, its groups, its
# home and shell.  Dies with the reason when the caller is not root, the
# account does not exist, or it is root.
sub account ($user) {
    die "only root can start a program as another account\n" if $EUID != 0;
    my @pw = getpwnam($user) or die "there is no account \"$user\"\n";
    die "\"$user\" is root\n" if $pw[2] == 0;
    my %gid = ( $pw[3] => 1 );
    setgrent();
    while ( my @gr = getgrent() ) {
        $gid{ $gr[2] } = 1 if grep { $_ eq $user } split ' ', $gr[3] // '';
    }
    endgrent();
    return {
        name   => $user,
        uid    => $pw[2],
        gid    => $pw[3],
        home   => $pw[7],
        shell  => $pw[8] || '/bin/sh',
        groups => [ sort { $a <=> $b } keys %gid ],
    };
}

# In the child, as root: give the terminal to the account, then become the
# account for good -- its groups, its group, its user, in that order -- with
# an environment that carries nothing of root's.  The change is checked; if
# any part of it did not take, the child ends here and nothing is run.
sub become ( $as, $tty ) {
    my ( $uid, $gid ) = @{$as}{qw(uid gid)};
    my $ttygid = getgrnam('tty') // $gid;
    chown $uid, $ttygid, $tty;
    chmod oct(620), $tty;

    $EGID = join ' ', $gid, @{ $as->{groups} };    ## no critic (Variables::RequireLocalizedPunctuationVars)
    POSIX::setgid($gid);
    POSIX::setuid($uid);

    # Every identity is the account's now, and root cannot be had back.
    my $changed =
         POSIX::getuid() == $uid
      && POSIX::geteuid() == $uid
      && POSIX::getgid() == $gid
      && POSIX::getegid() == $gid;
    my $root_again = POSIX::setuid(0) ? 1 : 0;
    POSIX::_exit(125) if $root_again or not $changed;

    my %keep =
      map { $_ => $ENV{$_} } grep { defined $ENV{$_} } qw(LANG LC_ALL TZ);
    %ENV = (    ## no critic (Variables::RequireLocalizedPunctuationVars)
        %keep,
        PATH    => '/usr/local/bin:/usr/bin:/bin',
        HOME    => $as->{home},
        USER    => $as->{name},
        LOGNAME => $as->{name},
        SHELL   => $as->{shell},
    );
    umask oct(22);
    chdir $as->{home} or chdir '/';
    return;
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

With C<user>, which only root may give, the program runs as that account: the
terminal is handed to it, the process takes the account's groups, group and
user for good, and the environment is rebuilt from the account (C<HOME>,
C<USER>, C<LOGNAME>, C<SHELL>, a plain C<PATH>). The change is checked in the
child before anything is run.

=head2 account

Looks an account up for C<spawn>; dies with the reason when it cannot be used.

=head2 become

The change of account, called in the child by C<spawn>.

=head2 resize

Sets the size of the terminal behind a master handle.

=head1 SEE ALSO

L<ccfe(1)>

=cut
