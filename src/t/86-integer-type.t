#!/usr/bin/perl
#
# The INTEGER field type: an optional leading "-" and digits, nothing else.
#
# Letters, a point, a comma and a "+" cannot be typed into an INTEGER field,
# and a "-" is accepted only as the first character.  A NUMERIC field beside
# it still takes the wider set.  `ccfe -k` accepts the type.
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
my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install failed: $log" unless $? == 0 && -x "$prefix/bin/ccfe";

my $objs = "$prefix/share/ccfe/objects/ccfe";
open( my $fh, '>', "$objs/intf.form" ) or plan skip_all => "write: $!";
print {$fh} <<'FORM';
title { Integer test }
field {
  id    = COUNT
  len   = 12
  type  = INTEGER
  label = Count
}
field {
  id    = RATIO
  len   = 12
  type  = NUMERIC
  label = Ratio
}
action { run:echo GOT-[%{COUNT}]-[%{RATIO}]-END }
FORM
close($fh);

plan tests => 4;

my $lint = `"$prefix/bin/ccfe" -k intf 2>&1`;
is( $?, 0, 'ccfe -k accepts type = INTEGER' ) or diag $lint;

my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'intf' );
$pty->pump(1.3);
$pty->send("ab-1.2,3+x-4-");    # letters . , + and a later - are refused
$pty->pump(0.5);
$pty->send("\eOB");            # next field: RATIO
$pty->pump(0.3);
$pty->send("a1.5,-2");         # NUMERIC keeps its wider set (letters out)
$pty->pump(0.5);
$pty->send("\r");
$pty->pump(1.5);
like( $pty->screen, qr/GOT-\[-1234\]-\[1\.5,-2\]-END/,
    'INTEGER took only the digits' );

$pty->send("\e");
$pty->pump(0.3);
$pty->send("\e");
$pty->pump(0.3);

my $pty2 = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'intf' );
$pty2->pump(1.3);
$pty2->send("5-7");            # a "-" after a digit is refused
$pty2->pump(0.3);
$pty2->send("\r");
$pty2->pump(1.5);
like( $pty2->screen, qr/GOT-\[57\]-\[\]-END/, 'a - after a digit is refused' );
$pty2->send("\e");
$pty2->pump(0.3);
$pty2->send("\e");

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
