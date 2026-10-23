#!/usr/bin/perl
#
# Message files are data, not Perl.  CCFE::Messages parses `ID = "text"` lines
# without evaluating anything; the shipped msg/C/ccfe must parse to exactly what
# the old eval-based loader produced.
#
use strict;
use warnings;
use Test::More;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use File::Temp qw(tempdir);

use_ok('CCFE::Messages') or BAIL_OUT('cannot load CCFE::Messages');

# The IDs ccfe.pl accepts: read them from its load_msgs() list.
my $script = do { local ( @ARGV, $/ ) = ("$Bin/../ccfe.pl"); <> };
my ($list) = $script =~ /my \@msg_id = qw\((.*?)\);/s;
my @ids = split ' ', $list;
cmp_ok( scalar @ids, '>', 50, 'read the accepted message IDs from ccfe.pl' );

# The old loader, kept here as the reference: each line becomes
# `$ID=<perl string>` and is eval'd.  Run it in a scratch package.
sub old_eval_loader {
    my ($file) = @_;
    my %out;
    open( my $in, '<', $file ) or die;
    while (<$in>) {
        chop;
        next if /^\s*#/;
        next if /^$/;
        s/\s*#.*$//;
        s/^\s*([\w\[\]]+)\s*=\s*(.+)?/\$\U$1\E=$2/;
        my $id = uc($1);
        ($id) = (/^\s*(\S+)\s*=/) if !$id;
        next unless grep { $_ eq $id } @ids;
        my $v = eval "no strict; my \$x; \$x = $2; \$x";    ## no critic
        $out{$id} = $v;
    }
    close $in;
    return \%out;
}

my $shipped = "$Bin/../msg/C/ccfe";
ok( -f $shipped, 'shipped message file present' );
my ( $new, $unknown, $bad ) = CCFE::Messages::parse_file( $shipped, \@ids );
is_deeply( $bad,     [], 'every line of the shipped file is a well-formed assignment' );
is_deeply( $unknown, [], 'every ID in the shipped file is one ccfe.pl accepts' );
my $old = old_eval_loader($shipped);
is_deeply( $new, $old, 'shipped msg/C/ccfe parses to what the eval loader gave' );
cmp_ok( scalar keys %$new, '>', 50, '  (and it is a substantial table)' );

# Data, never code.
my $dir    = tempdir( CLEANUP => 1 );
my $marker = "$dir/RAN";
my $file   = "$dir/ccfe";
open( my $fh, '>', $file ) or die;
print {$fh} <<"MSG";
# comment
NULL_LIST_MSG = "plain \\"quoted\\" a\\\\b\\ttab"   # trailing comment
EMPTY_LIST_MSG = "x \$HOME \@ARGV # not a comment"
RELOAD_MSG = "a"; system("touch $marker")
BOGUS_ID = "y"
THEME_TITLE = "\${\\ system('touch $marker') }"
ERR_LITTLE_SCREEN[1] = "second"
not an assignment
MSG
close $fh;
my ( $v, $u, $b ) = CCFE::Messages::parse_file( $file, \@ids );
ok( !-e $marker, 'no message text is ever run as code' );
is( $v->{NULL_LIST_MSG}, "plain \"quoted\" a\\b\ttab", 'escapes and a trailing comment' );
is( $v->{EMPTY_LIST_MSG}, 'x $HOME @ARGV # not a comment',
    'dollar, at and hash inside the quotes are plain characters' );
ok( !exists $v->{RELOAD_MSG}, 'a line with trailing code is rejected, not partly used' );
is( $v->{THEME_TITLE}, '${ system(\'touch ' . $marker . '\') }', 'interpolation syntax stays literal' );
is( $v->{'ERR_LITTLE_SCREEN[1]'}, 'second', 'an indexed ID is accepted' );
is_deeply( $u, ['BOGUS_ID'], 'an unknown ID is reported' );
is( scalar @$b, 2, 'malformed lines are reported' );

eval { CCFE::Messages::parse_file( "$dir/nope", \@ids ) };
like( $@, qr/cannot open/, 'a missing file dies with a clear message' );

done_testing;
