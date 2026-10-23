#!/usr/bin/perl
#
# No sub in the perlcritic-gated sources takes more than five arguments.
#
# Perl::Critic's Subroutines::ProhibitManyArgs (severity 3, gated on src/lib,
# src/t/lib and src/tools/ccfe-gen) counts subroutine SIGNATURES differently
# by version: 1.152 (Ubuntu 24.04) counts every variable in the signature, so
# a default that is itself a variable (`$path = $DEFAULT_PATH`) is one more
# argument; 1.156 (Ubuntu 26.04, Debian 13) does not flag those subs.  A sub
# can therefore pass on one host and fail on another.  This test applies the
# stricter count without depending on the installed version.
#
use strict;
use warnings;
use FindBin qw($Bin);
use File::Find;
use Test::More;

my $MAX  = 5;    # Subroutines::ProhibitManyArgs' default max_arguments
my $root = "$Bin/..";

my @files;
find( sub { push @files, $File::Find::name if /\.pm$/ }, "$root/lib", "$root/t/lib" );
push @files, "$root/tools/ccfe-gen";

my @over;
for my $f ( sort @files ) {
    open( my $fh, '<', $f ) or die "read $f: $!";
    my $src = do { local $/; <$fh> };
    close $fh;
    while ( $src =~ /^\s*sub\s+(\w+)\s*\(([^)]*)\)/mg ) {
        my ( $name, $sig ) = ( $1, $2 );
        my $vars = () = $sig =~ /[\$\@%]\w+/g;
        ( my $short = $f ) =~ s{^\Q$root\E/}{};
        push @over, "$short: $name has $vars signature variables" if $vars > $MAX;
    }
}

cmp_ok( scalar @files, '>', 5, 'found the gated sources' );
is_deeply( \@over, [], "no signature has more than $MAX variables (ProhibitManyArgs)" )
  or diag( join "\n", @over );

done_testing;
