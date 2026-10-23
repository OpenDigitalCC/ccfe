#!/usr/bin/perl
#
# The json(...) list_cmd source, end to end: a pick-list filled from a command
# that answers JSON (value and description from named keys, an optional path
# to the array), a second list that depends on the first field, the chosen
# values reaching the action, a clear error for bad JSON, and `ccfe -k`
# checking the json(...) head.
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

open( my $jf, '>', "$prefix/agents.json" ) or plan skip_all => "write: $!";
print {$jf}
  '{"agents":[{"name":"web-01","host":"10.0.0.5"},{"name":"db-01","host":"10.0.0.6"}]}';
close($jf);
open( $jf, '>', "$prefix/broken.json" ) or plan skip_all => "write: $!";
print {$jf} '{"agents":[{"name":';
close($jf);

open( my $fh, '>', "$objs/jsonlist.form" ) or plan skip_all => "write: $!";
print {$fh} <<"FORM";
title { JSON list test }
field {
  id       = AGENT
  len      = 20
  type     = STRING
  label    = Agent
  list_cmd = json(value=name,descr=host,path=agents):cat $prefix/agents.json
}
field {
  id       = CHK
  len      = 20
  type     = STRING
  label    = Check
  list_cmd = json(value=check):single-val:printf '[{"check":"disk-%s"}]' "\$CCFE_FIELD_AGENT"
}
field {
  id       = BAD
  len      = 20
  type     = STRING
  label    = Broken
  list_cmd = json(value=name,path=agents):cat $prefix/broken.json
}
action { run:echo AGENT=%{AGENT} CHK=%{CHK} }
FORM
close($fh);

open( $fh, '>', "$objs/jsonbad.form" ) or plan skip_all => "write: $!";
print {$fh} <<'FORM';
title { Bad head }
field {
  id       = X
  len      = 10
  type     = STRING
  label    = X
  list_cmd = json(descr=host):cat nothing
}
action { run:true }
FORM
close($fh);

open( $fh, '>', "$objs/jsonopt.form" ) or plan skip_all => "write: $!";
print {$fh} <<'FORM';
title { Bad option }
field {
  id       = X
  len      = 10
  type     = STRING
  label    = X
  list_cmd = json(value=a,colour=host):cat nothing
}
action { run:true }
FORM
close($fh);

plan tests => 10;

# ---- ccfe -k checks the head -------------------------------------------
my $out = `"$prefix/bin/ccfe" -k jsonlist 2>&1`;
is( $? >> 8, 0, '-k: a valid json(...) head passes' ) or diag($out);
$out = `"$prefix/bin/ccfe" -k jsonbad 2>&1`;
is( $? >> 8, 1, '-k: json(...) without value=KEY is an error' );
$out = `"$prefix/bin/ccfe" -k jsonopt 2>&1`;
is( $? >> 8, 1, '-k: an unknown json(...) option is an error' );

# ---- the form ------------------------------------------------------------
my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'jsonlist' );
$pty->pump(1.3);

$pty->send("\eOQ");    # F2 on AGENT
$pty->pump(1.0);
like( $pty->screen, qr/web-01\s+10\.0\.0\.5/, 'list shows the first entry with its description' );
like( $pty->screen, qr/db-01\s+10\.0\.0\.6/,  '  and the second' );

$pty->send("\eOB");    # down to db-01
$pty->pump(0.3);
$pty->send("\r");      # choose it
$pty->pump(0.6);

$pty->send("\eOB");    # next field: CHK
$pty->pump(0.3);
$pty->send("\eOQ");    # F2: printf uses $CCFE_FIELD_AGENT
$pty->pump(1.0);
like( $pty->screen, qr/disk-db-01/, 'a dependent list reads the first field' );
$pty->send("\r");
$pty->pump(0.6);

$pty->send("\e[15~");    # F5 = show action
$pty->pump(0.8);
like( $pty->screen, qr/AGENT='db-01' CHK='disk-db-01'/,
    'the chosen values (without descriptions) reach the action' );
$pty->send("\r");
$pty->pump(0.4);

$pty->send("\eOB");      # BAD field
$pty->pump(0.3);
$pty->send("\eOQ");
$pty->pump(1.0);
like( $pty->screen, qr/invalid JSON/, 'invalid JSON shows an error in the list' );
$pty->send("\e");
$pty->pump(0.4);
$pty->send("\r");
$pty->pump(0.4);

# still alive: the form answers a key
$pty->send("\e[15~");
$pty->pump(0.6);
like( $pty->screen, qr/AGENT='db-01' CHK='disk-db-01'/, 'ccfe keeps running after the error' );
$pty->send("\r");
$pty->pump(0.3);
$pty->send("\e");
$pty->pump(0.3);
$pty->send("\e");

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
