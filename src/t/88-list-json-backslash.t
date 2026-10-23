#!/usr/bin/perl
#
# A json(...) list value that ends in a backslash (or holds blanks and
# backslashes) comes out of the pick-list as it went in.  The list line writes
# a backslash and a blank in the value with a backslash each, and the chooser
# reads them back, so the value never swallows its description or loses a
# character.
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

open( my $jf, '>', "$prefix/vals.json" ) or plan skip_all => "write: $!";
print {$jf} '[{"v":"C:\\\\dir\\\\","d":"first entry"},{"v":"two words\\\\","d":"second entry"}]';
close($jf);

open( my $fh, '>', "$objs/bslash.form" ) or plan skip_all => "write: $!";
print {$fh} <<"FORM";
title { Backslash list }
field {
  id       = V
  len      = 30
  type     = STRING
  label    = Value
  list_cmd = json(value=v,descr=d):cat $prefix/vals.json
}
action { run:echo V=%{V} }
FORM
close($fh);

plan tests => 5;

my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'bslash' );
$pty->pump(1.3);
$pty->send("\eOQ");    # F2: the list
$pty->pump(1.0);
like( $pty->screen, qr/C:\\dir\\\s+first entry/, 'the value ends in a backslash and its description follows' );
like( $pty->screen, qr/two words\\\s+second entry/, '  a value with a blank and a trailing backslash too' );

$pty->send("\r");      # choose the first
$pty->pump(0.6);
$pty->send("\e[15~");    # F5 = show action
$pty->pump(0.8);
like( $pty->screen, qr/V='C:\\dir\\'/, 'the first value reaches the action whole' );
$pty->send("\r");
$pty->pump(0.4);

$pty->send("\eOQ");
$pty->pump(0.8);
$pty->send("\eOB");
$pty->pump(0.3);
$pty->send("\r");
$pty->pump(0.6);
$pty->send("\e[15~");
$pty->pump(0.8);
like( $pty->screen, qr/V='two words\\'/, 'a value with a blank and a trailing backslash reaches the action whole' );
$pty->send("\r");
$pty->pump(0.3);
$pty->send("\e");
$pty->pump(0.3);
$pty->send("\e");

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
