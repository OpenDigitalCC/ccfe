#!/usr/bin/perl
#
# The installed man pages name the real directories: every *_PLACEHOLDER of
# the sources is substituted by install.sh, the objects directory included, and
# the sources do not spell the objects directory as a literal path (which would
# be wrong for any prefix but the default).
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/lib";
use File::Temp qw(tempdir);
use Test::More;

my $src = "$Bin/..";

use CCFE::Test::Env;
plan skip_all => 'no installer' unless -f "$src/install.sh";

# The placeholders the sources use are the ones install.sh substitutes.
open( my $ih, '<', "$src/install.sh" ) or die "read install.sh: $!";
my $inst = do { local $/; <$ih> };
close($ih);
my %used;
for my $man ( glob("$src/man/*.[0-9]") ) {
    open( my $fh, '<', $man ) or die "read $man: $!";
    local $/;
    my $text = <$fh>;
    close($fh);
    $used{$_}++ for $text =~ /\b([A-Z]+_DIR_PLACEHOLDER)\b/g;
    unlike( $text, qr{<prefix>/share/ccfe/objects},
        "$man: the objects directory is not spelled as a literal path" );
}
ok( $used{OBJ_DIR_PLACEHOLDER}, 'the man pages use OBJ_DIR_PLACEHOLDER' );
for my $ph ( sort keys %used ) {
    like( $inst, qr/s\/\Q$ph\E\//, "install.sh substitutes $ph" );
}

my $prefix = tempdir( CLEANUP => 1 );
my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
is( $?, 0, 'install.sh -b runs' ) or diag $log;

my @pages = glob("$prefix/man/man*/*");
ok( scalar @pages, 'man pages were installed' );
for my $page (@pages) {
    open( my $fh, '<', $page ) or die "read $page: $!";
    local $/;
    my $text = <$fh>;
    close($fh);
    unlike( $text, qr/_PLACEHOLDER/, "$page: no placeholder is left" );
}
{
    open( my $fh, '<', "$prefix/man/man1/ccfe.1" ) or die "read ccfe.1: $!";
    local $/;
    my $text = <$fh>;
    close($fh);
    like( $text, qr{\Q$prefix\E/share/ccfe/objects/ccfe},
        'ccfe.1 names the objects directory of this install' );
}
done_testing;
