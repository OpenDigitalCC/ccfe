#!/usr/bin/perl
#
# Unit tests for CCFE::Capture -- line assembly and wait-status decoding.
#
# Regression: the old inline code dropped a final line that was false in Perl
# ("0"), so output "0" counted as no lines and "a\n0" as [a].
#
use strict;
use warnings;
use Test::More;
use FindBin qw($Bin);
use lib "$Bin/../lib";

use_ok('CCFE::Capture') or BAIL_OUT('cannot load CCFE::Capture');

# Run a whole stream, given as chunks, through feed()/finish().
sub lines_of {
    my @chunks = @_;
    my ( @all, $carry );
    $carry = '';
    for my $c (@chunks) {
        my ( $l, $n ) = CCFE::Capture::feed( $carry, $c );
        push @all, @$l;
        $carry = $n;
    }
    my $last = CCFE::Capture::finish($carry);
    push @all, $last if defined $last;
    return \@all;
}

is_deeply( lines_of("0"),         ['0'],      'lone "0", no newline, is a line' );
is_deeply( lines_of("0\n"),       ['0'],      'lone "0" with newline' );
is_deeply( lines_of("a\n0"),      [ 'a', '0' ], '"a\\n0" keeps the final 0' );
is_deeply( lines_of("a\n0\n"),    [ 'a', '0' ], '"a\\n0\\n" keeps the 0' );
is_deeply( lines_of(""),          [],         'empty output is no lines' );
is_deeply( lines_of(),            [],         'no chunks is no lines' );
is_deeply( lines_of("a\nb"),      [ 'a', 'b' ], 'no final newline: tail kept' );
is_deeply( lines_of("a\nb\n"),    [ 'a', 'b' ], 'final newline: no extra line' );
is_deeply( lines_of("a\r\nb\r\n"), [ 'a', 'b' ], 'CRLF is stripped' );
is_deeply( lines_of("a\n\n"),     [ 'a', '' ], 'a final empty line is kept' );
is_deeply( lines_of("\n"),        [''],       'a single newline is one empty line' );
is_deeply( lines_of( "he", "llo\nwor", "ld\n0" ),
    [ 'hello', 'world', '0' ], 'chunks split mid-line are joined' );
is_deeply( lines_of( "a\r", "\nb" ), [ 'a', 'b' ], 'CR and LF split across chunks' );
is_deeply( lines_of( "a", "\n", "\n", "0" ),
    [ 'a', '', '0' ], 'chunk that is only a newline' );

my ( $l, $c ) = CCFE::Capture::feed( '', "x\ny" );
is_deeply( [ $l, $c ], [ ['x'], 'y' ], 'feed returns lines and carry' );
is( CCFE::Capture::finish(''),    undef, 'finish of empty carry is undef' );
is( CCFE::Capture::finish(undef), undef, 'finish of undef carry is undef' );
is( CCFE::Capture::finish('0'),   '0',   'finish keeps a "0" carry' );

# ---- decode_status ------------------------------------------------------
is_deeply( CCFE::Capture::decode_status(0),
    { code => 0, signal => 0, core => 0 }, 'status 0' );
is( CCFE::Capture::decode_status( 3 << 8 )->{code}, 3, 'exit 3' );
is( CCFE::Capture::decode_status( 255 << 8 )->{code}, 255, 'exit 255' );
my $k = CCFE::Capture::decode_status(9);
is_deeply( $k, { code => 137, signal => 9, core => 0 }, 'SIGKILL is 137' );
is( CCFE::Capture::decode_status(15)->{code}, 143, 'SIGTERM is 143' );
my $core = CCFE::Capture::decode_status( 11 | 128 );
is_deeply( $core, { code => 139, signal => 11, core => 1 }, 'core flag split off' );
is( CCFE::Capture::decode_status(-1)->{code}, 255, 'wait failure is 255' );
is( CCFE::Capture::decode_status(undef)->{code}, 255, 'undef status is 255' );

done_testing;
