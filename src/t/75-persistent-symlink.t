#!/usr/bin/perl
#
# Persistent field values are written into a per-user directory.  The file is
# created without following a symbolic link (a link planted at its path is
# replaced, never written through), mode 0600, and the value comes back the next
# time the form opens.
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
my $ilog   = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install failed: $ilog"
  unless $? == 0 && -x "$prefix/bin/ccfe";

my $objs = "$prefix/share/ccfe/objects/ccfe";
open( my $fh, '>', "$objs/pers.form" ) or plan skip_all => "write: $!";
print {$fh} <<'FORM';
title { Persistent test }
field {
  id      = NAME
  len     = 20
  type    = STRING
  persist = YES
  label   = Name
}
action { run:true }
FORM
close($fh);

plan tests => 10;

# The per-user data dir of the hermetic HOME loaded with the Pty helper.
my $pers = "$ENV{XDG_DATA_HOME}/ccfe/persistent";

sub slurp {
    my ($f) = @_;
    open( my $in, '<', $f ) or return '';
    local $/;
    my $t = <$in>;
    close($in);
    return $t;
}

# Open the form, type $text (if any), submit, leave; return the first screen.
sub session {
    my ($text) = @_;
    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'pers' );
    $pty->pump(1.3);
    my $first = $pty->screen;
    if ( defined $text ) {
        $pty->send($text);
        $pty->pump(0.4);
        $pty->send("\r");
        $pty->pump(1.5);
    }
    for ( 1 .. 3 ) { $pty->send("\e"); $pty->pump(0.3); }
    $pty->wait(3);
    return $first;
}

sub saved_files {
    opendir( my $dh, $pers ) or return ();
    my @f = grep { !/^\./ } readdir $dh;
    closedir $dh;
    return map { "$pers/$_" } sort @f;
}

# ---- an ordinary save, then the value comes back -------------------------
session('alice');
my @files = saved_files();
is( scalar @files, 1, 'submitting a form with a persistent field writes one file' );
my $file = $files[0] // "$pers/none";
like( slurp($file), qr/^NAME=alice$/m, '  holding the value' );
is( sprintf( '%04o', ( stat $file )[2] & 07777 ), '0600', '  mode 0600' );
like( session(undef), qr/alice/, 'the saved value is shown when the form opens again' );

# ---- a symbolic link planted at the path is not written through ----------
my $victim = "$ENV{HOME}/victim";
open( my $v, '>', $victim ) or die "write $victim: $!";
print {$v} "# untouched\n";
close($v);
unlink $file;
symlink( $victim, $file ) or die "symlink: $!";
ok( -l $file, 'set-up: the persistent path is now a link to another file' );

session('bob');
is( slurp($victim), "# untouched\n", 'the link target is not written' );
ok( !-l $file, '  the link is replaced by a plain file' );
like( slurp($file), qr/^NAME=bob$/m, '  which holds the new value' );
is( sprintf( '%04o', ( stat $file )[2] & 07777 ), '0600', '  mode 0600' );

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
