package CCFE::Mirror;

# The screen mirror: a description of what ccfe is showing, written as one JSON
# object per line to a file descriptor the parent process handed over.
#
# ccfe-web (and anything else that wants to follow a session: a second person,
# an AI assistant) starts the ordinary curses program on a pseudo-terminal and
# names an inherited descriptor in CCFE_MIRROR_FD.  The program draws with
# curses exactly as it always does; next to that, each screen says what it is
# -- a menu with these items, a form with these fields, a command's output --
# so a page can show the same screen in its own style.  Input still arrives as
# keystrokes on the terminal, so there is one program and one behaviour.
#
# Without CCFE_MIRROR_FD nothing is opened and publish() returns at once.
#
# Strings are passed through as the bytes ccfe holds (UTF-8 in a UTF-8 locale):
# the encoder is left in character mode and the handle is raw, so each byte is
# written as it is and the line stays valid UTF-8 JSON.

use v5.36;
use Fcntl qw(F_GETFD F_SETFD FD_CLOEXEC);

our $VERSION = '3.1';

my ( $fh, $json );

# Adopt the descriptor named in the environment.  The variable is removed so no
# child sees it, and the descriptor is closed across exec, which is how the
# reader learns that ccfe has become another program (the exec: verb).
# Returns true when a mirror is open.
sub open_from_env ( $env = \%ENV ) {
    my $fd = delete $env->{CCFE_MIRROR_FD};
    return 0 if not defined $fd or $fd !~ /^[0-9]+$/ or $fd < 3;
    open( my $h, '>&=', $fd ) or return 0;    ## no critic (InputOutput::RequireBriefOpen)
    my $flags = fcntl( $h, F_GETFD, 0 ) // 0;
    fcntl( $h, F_SETFD, $flags | FD_CLOEXEC );
    binmode $h;
    $h->autoflush(1);
    require JSON::PP;
    $json = JSON::PP->new->canonical;
    $fh   = $h;
    return 1;
}

sub active () { return defined $fh ? 1 : 0 }

# Write one message.  A reader that has gone away ends the mirror quietly: the
# session on the terminal carries on.
sub publish ($msg) {
    return 0 unless defined $fh;
    my $line = eval { $json->encode($msg) };
    return 0 unless defined $line;
    local $SIG{PIPE} = 'IGNORE';
    if ( !print {$fh} $line, "\n" ) {
        close $fh;
        undef $fh;
        return 0;
    }
    return 1;
}

1;

__END__

=head1 NAME

CCFE::Mirror - publish the current screen as JSON lines

=head1 SYNOPSIS

    use CCFE::Mirror;
    CCFE::Mirror::open_from_env();
    CCFE::Mirror::publish( { screen => 'menu', title => 'Main', items => [] } )
      if CCFE::Mirror::active();

=head1 DESCRIPTION

When the environment names an inherited descriptor in C<CCFE_MIRROR_FD>, each
ccfe screen writes a description of itself there, one JSON object per line.
F<ccfe-web> reads them to show the session in a browser and to an assistant.
The curses display and the keyboard are unchanged.

=head1 FUNCTIONS

=head2 open_from_env

Adopts the descriptor, removes the variable from the environment and marks the
descriptor close-on-exec. Returns true when a mirror is open.

=head2 active

True while a mirror is open.

=head2 publish

    CCFE::Mirror::publish( \%message );

Writes one message. Returns true when it was written.

=head1 SEE ALSO

L<ccfe(1)>

=cut
