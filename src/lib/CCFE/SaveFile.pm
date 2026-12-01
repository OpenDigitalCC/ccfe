package CCFE::SaveFile;

# Writing a file the user asked the output browser to save.
#
# The name is the user's, the directory may be the user's, and a hostile
# directory can hold a symlink where the file is about to go.  So a save
#
#   - creates the file with sysopen O_CREAT|O_EXCL|O_NOFOLLOW, mode 0600
#     (0700 for a saved script): it never writes through a symlink and never
#     changes the mode of a path afterwards;
#   - when the name already exists, asks (the caller's callback) and then
#     replaces it: the new content goes to a fresh file in the same directory
#     and is renamed over the old name.  A symlink at the name is replaced,
#     not followed, so what it pointed at is untouched;
#   - under restricted mode takes a plain file name only (no '/', no leading
#     '.') and puts the file in one fixed per-user directory, created 0700.
#
# No curses, no globals; the caller supplies the content writer and the
# overwrite question.

use v5.36;
use Fcntl      qw(O_WRONLY O_CREAT O_EXCL O_NOFOLLOW);
use File::Path ();
use POSIX      ();

our $VERSION = '3.2';

# The longest name accepted (a file name component is at most 255 bytes; leave
# room for the temp-file prefix).
my $NAME_MAX = 200;

# restricted_name($name) -> (1) | (0, $reason)
# $reason is one of: empty, slash, dot, control, long.
sub restricted_name ($name) {
    return ( 0, 'empty' ) unless defined $name and length $name;
    return ( 0, 'slash' )   if $name =~ m{/};
    return ( 0, 'dot' )     if $name =~ /^\./;
    return ( 0, 'control' ) if $name =~ /[\x00-\x1f\x7f]/;
    return ( 0, 'long' )    if length $name > $NAME_MAX;
    return (1);
}

# saved_dir($home, $xdg_data_home) -> the fixed directory restricted saves go in.
sub saved_dir ( $home, $xdg = undef ) {
    my $base =
      ( defined $xdg and length $xdg )
      ? $xdg
      : ( $home // '' ) . '/.local/share';
    return "$base/ccfe/saved";
}

# ensure_private_dir($dir) -> (1) | (0, $error)
# Creates $dir (and missing parents) mode 0700.  An existing $dir must be a
# real directory (not a symlink) owned by the caller and closed to group and
# others, else it is refused.
sub ensure_private_dir ($dir) {
    if ( !-e $dir && !-l $dir ) {
        File::Path::make_path( $dir, { mode => oct(700), error => \my $err } );
        return ( 0, "cannot create $dir: " . ( $! || 'error' ) )
          if $err and @{$err};
    }
    return ( 0, "$dir is a symbolic link" ) if -l $dir;
    my @st = stat $dir;
    return ( 0, "cannot stat $dir: $!" )    unless @st;
    return ( 0, "$dir is not a directory" ) unless -d _;
    return ( 0, "$dir is not owned by you" )    if $st[4] != $>;
    return ( 0, "$dir is open to other users" ) if $st[2] & oct(77);
    return (1);
}

# save($path, $mode, $writer, $confirm) -> { status, error }
#   $writer->($fh)  writes the content to the open handle
#   $confirm->()    true to overwrite an existing $path
# status: 'saved' | 'cancelled' (exists, not overwritten) | 'error' ($error set)
sub save ( $path, $mode, $writer, $confirm ) {
    my ( $fh, $errno ) = _open_new( $path, $mode );
    if ($fh) {
        my $ok = _fill( $fh, $writer );
        return { status => 'saved' } if $ok eq '1';
        unlink $path;    # the file is ours: it did not exist before
        return { status => 'error', error => $ok };
    }
    return { status => 'error', error => _strerror($errno) }
      unless $errno == POSIX::EEXIST();
    return { status => 'cancelled' } unless $confirm->();
    return _replace( $path, $mode, $writer );
}

# Replace $path through a temp file in its directory and a rename.
sub _replace ( $path, $mode, $writer ) {
    my ( $dir, $base ) =
      $path =~ m{^(.*)/([^/]*)\z}s ? ( $1, $2 ) : ( '.', $path );
    $dir = '/' if $dir eq '';
    my ( $fh, $errno, $tmp );
    for ( 1 .. 20 ) {
        $tmp = sprintf '%s/.ccfe-save-%d-%d', $dir, $$, int rand 1_000_000_000;
        ( $fh, $errno ) = _open_new( $tmp, $mode );
        last if $fh or $errno != POSIX::EEXIST();
    }
    return { status => 'error', error => _strerror($errno) } unless $fh;

    my $ok = _fill( $fh, $writer );
    if ( $ok ne '1' ) {
        unlink $tmp;
        return { status => 'error', error => $ok };
    }
    if ( !rename $tmp, $path ) {
        my $e = _strerror( $! + 0 );
        unlink $tmp;
        return { status => 'error', error => $e };
    }
    return { status => 'saved' };
}

sub _open_new ( $path, $mode ) {
    my $fh;
    return ( $fh, 0 )
      if sysopen( $fh, $path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, $mode );
    return ( undef, $! + 0 );
}

# Run the writer and close; '1' on success, else the error text.
sub _fill ( $fh, $writer ) {
    my $ok = eval { $writer->($fh); 1 };
    my $e  = $ok ? '' : ( $@ || 'write failed' );
    if ( !close $fh && $ok ) { $ok = 0; $e = "$!" }
    return $ok ? '1' : do { $e =~ s/\s+\z//; $e };
}

sub _strerror ($errno) {
    local $! = $errno;
    return "$!";
}

1;

__END__

=head1 NAME

CCFE::SaveFile - write a user-named file without following a symlink

=head1 SYNOPSIS

    use CCFE::SaveFile;
    my $r = CCFE::SaveFile::save( $path, 0600,
        sub ($fh) { print {$fh} $text },
        sub { ask_user('Overwrite?') } );
    # $r->{status}: saved | cancelled | error ($r->{error})

    my ($ok, $why) = CCFE::SaveFile::restricted_name($typed);
    my $dir = CCFE::SaveFile::saved_dir( $ENV{HOME}, $ENV{XDG_DATA_HOME} );

=head1 DESCRIPTION

See the comments at the top of the module.  A save never writes through a
symlink: the file is created with C<O_EXCL|O_NOFOLLOW>, and an existing name is
replaced by a rename of a fresh file in the same directory.

=head1 FUNCTIONS

=head2 save, restricted_name, saved_dir, ensure_private_dir

C<save($path, $mode, $writer, $confirm)> returns C<< { status => 'saved' } >>,
C<< { status => 'cancelled' } >> or C<< { status => 'error', error => $text } >>.
C<restricted_name> returns C<(1)> or C<(0, $reason)>.  C<ensure_private_dir>
returns C<(1)> or C<(0, $error)>.

=cut
