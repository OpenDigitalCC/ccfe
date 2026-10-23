#!/usr/bin/perl
#
# CCFE::SaveFile -- the output browser's save never follows a symlink and
# never writes outside the place it was told to.
#
use strict;
use warnings;
use Test::More;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use File::Temp qw(tempdir);
use File::Path qw(make_path);

use_ok('CCFE::SaveFile') or BAIL_OUT('cannot load CCFE::SaveFile');

my $dir = tempdir( CLEANUP => 1 );

sub slurp { my ($f) = @_; open( my $h, '<', $f ) or return; local $/; my $t = <$h>; close $h; return $t }
sub put { my ( $f, $t ) = @_; open( my $h, '>', $f ) or die "$f: $!"; print {$h} $t; close $h; return }
sub writer { my ($t) = @_; return sub { my ($fh) = @_; print {$fh} $t } }
my $never = sub { fail('overwrite must not be asked here'); 0 };

# ---- a new file ----------------------------------------------------------
{
    my $r = CCFE::SaveFile::save( "$dir/new.out", 0600, writer("hello\n"), $never );
    is( $r->{status}, 'saved', 'a new file is saved' );
    is( slurp("$dir/new.out"), "hello\n", '  with the content' );
    is( ( stat "$dir/new.out" )[2] & 07777, 0600, '  mode 0600' );
    $r = CCFE::SaveFile::save( "$dir/s.sh", 0700, writer("#!/bin/sh\n"), $never );
    is( ( stat "$dir/s.sh" )[2] & 07777, 0700, 'a saved script is 0700, set at creation' );
}

# ---- an existing file: ask, then replace ---------------------------------
{
    put( "$dir/exists.out", "old\n" );
    my $asked = 0;
    my $r = CCFE::SaveFile::save( "$dir/exists.out", 0600, writer("new\n"), sub { $asked++; 0 } );
    is( $r->{status}, 'cancelled', 'declined overwrite: cancelled' );
    is( slurp("$dir/exists.out"), "old\n", '  and the file is untouched' );
    $r = CCFE::SaveFile::save( "$dir/exists.out", 0600, writer("new\n"), sub { $asked++; 1 } );
    is( $r->{status}, 'saved', 'accepted overwrite: saved' );
    is( slurp("$dir/exists.out"), "new\n", '  new content' );
    is( $asked, 2, '  asked each time' );
    my @tmp = glob("$dir/.ccfe-save-*");
    is( scalar(@tmp), 0, '  no temp file left behind' );
}

# ---- a symlink at the name is never followed -----------------------------
{
    put( "$dir/victim", "precious\n" );
    symlink( "$dir/victim", "$dir/link.out" ) or die "symlink: $!";
    my $asked = 0;
    my $r = CCFE::SaveFile::save( "$dir/link.out", 0600, writer("overwritten\n"), sub { $asked++; 0 } );
    is( $r->{status}, 'cancelled', 'symlink at the name: treated as existing, asked' );
    is( slurp("$dir/victim"), "precious\n", '  target untouched when declined' );

    $r = CCFE::SaveFile::save( "$dir/link.out", 0600, writer("overwritten\n"), sub { 1 } );
    is( $r->{status}, 'saved', 'symlink at the name, overwrite accepted' );
    is( slurp("$dir/victim"), "precious\n", '  the link target is STILL untouched' );
    ok( !-l "$dir/link.out", '  the name is now a regular file, not the link' );
    is( slurp("$dir/link.out"), "overwritten\n", '  with the new content' );
}
{
    symlink( "$dir/not-there", "$dir/dangling.out" ) or die;
    my $r = CCFE::SaveFile::save( "$dir/dangling.out", 0600, writer("x\n"), sub { 0 } );
    is( $r->{status}, 'cancelled', 'a dangling symlink is not created through' );
    ok( !-e "$dir/not-there", '  the missing target was not created' );
}

# ---- errors ---------------------------------------------------------------
{
    my $r = CCFE::SaveFile::save( "$dir/no/such/dir/f", 0600, writer("x"), $never );
    is( $r->{status}, 'error', 'a missing directory is an error' );
    like( $r->{error}, qr/No such file/i, '  naming the reason' );
    make_path("$dir/adir");
    $r = CCFE::SaveFile::save( "$dir/adir", 0600, writer("x"), sub { 1 } );
    is( $r->{status}, 'error', 'a directory at the name is an error, not replaced' );
    ok( -d "$dir/adir", '  and still a directory' );
    $r = CCFE::SaveFile::save( "$dir/boom", 0600, sub { die "disk on fire\n" }, $never );
    is( $r->{status}, 'error', 'a writer that dies is an error' );
    like( $r->{error}, qr/disk on fire/, '  with its message' );
    ok( !-e "$dir/boom", '  and the half-written file is removed' );
}

# ---- restricted names ------------------------------------------------------
for my $ok (qw(out.txt report my-file_1 a)) {
    is_deeply( [ CCFE::SaveFile::restricted_name($ok) ], [1], "name '$ok' is accepted" );
}
my %bad = (
    ''           => 'empty',
    '../x'       => 'slash',
    'a/b'        => 'slash',
    '/etc/passwd' => 'slash',
    '..'         => 'dot',
    '.'          => 'dot',
    '.hidden'    => 'dot',
    ".bashrc"    => 'dot',
    "a\nb"       => 'control',
    "a\0b"       => 'control',
    ( 'x' x 300 ) => 'long',
);
for my $name ( sort keys %bad ) {
    my ( $ok, $why ) = CCFE::SaveFile::restricted_name($name);
    my $shown = length $name > 20 ? 'x' x 20 . '...' : $name;
    $shown =~ s/([^ -~])/sprintf '\\x%02x', ord $1/ge;
    is( $ok ? 'accepted' : $why, $bad{$name}, "name '$shown' refused: $bad{$name}" );
}
my ( $u, $why ) = CCFE::SaveFile::restricted_name(undef);
is( $why, 'empty', 'undef is empty' );

# ---- the fixed directory -----------------------------------------------------
is( CCFE::SaveFile::saved_dir( '/home/u', undef ), '/home/u/.local/share/ccfe/saved', 'saved dir under HOME' );
is( CCFE::SaveFile::saved_dir( '/home/u', '' ),    '/home/u/.local/share/ccfe/saved', '  empty XDG_DATA_HOME ignored' );
is( CCFE::SaveFile::saved_dir( '/home/u', '/x/data' ), '/x/data/ccfe/saved', '  XDG_DATA_HOME honoured' );
{
    my $d = "$dir/data/ccfe/saved";
    my ( $ok, $e ) = CCFE::SaveFile::ensure_private_dir($d);
    ok( $ok, 'the saved dir is created' ) or diag $e;
    is( ( stat $d )[2] & 07777, 0700, '  mode 0700' );
    ok( ( CCFE::SaveFile::ensure_private_dir($d) )[0], '  and accepted again' );
    chmod 0755, $d;
    ( $ok, $e ) = CCFE::SaveFile::ensure_private_dir($d);
    ok( !$ok && $e =~ /open to other/, 'an existing dir open to others is refused' );
    chmod 0700, $d;
    symlink( $dir, "$dir/dirlink" ) or die;
    ( $ok, $e ) = CCFE::SaveFile::ensure_private_dir("$dir/dirlink");
    ok( !$ok && $e =~ /symbolic link/, 'a symlink as the saved dir is refused' );
}

done_testing;
