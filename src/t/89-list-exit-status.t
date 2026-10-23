#!/usr/bin/perl
#
# A pick-list command that exits non-zero is an error, reported with its exit
# status, whatever it wrote to stderr; its output lines are discarded.  A
# command that exits 0 lists as before (an empty result gets the "Nothing to
# choose from" notice).  A `default = command:` that exits non-zero gives the
# field the same ERROR! it gets for any failed default.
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
plan skip_all => "install failed: $ilog" unless $? == 0 && -x "$prefix/bin/ccfe";

my $objs = "$prefix/share/ccfe/objects/ccfe";

sub put {
    my ( $file, $text ) = @_;
    open( my $fh, '>', $file ) or die "write $file: $!";
    print {$fh} $text;
    close($fh);
    return;
}

my %list = (
    silent   => q{command:single-val:sh -c 'exit 3'},
    without  => q{command:single-val:sh -c 'echo alpha-line; echo beta-line; exit 1'},
    nomatch  => q{command:single-val:grep nomatch /dev/null},
    ortrue   => q{command:single-val:grep nomatch /dev/null || true},
    good     => q{command:single-val:printf 'one-entry\ntwo-entry\n'},
    jsonfail => q{json(value=name):sh -c 'echo "[{\"name\":\"json-entry\"}]"; exit 4'},
);
for my $name ( sort keys %list ) {
    put( "$objs/ls$name.form", <<"FORM" );
title { List $name }
field {
  id       = PICK
  len      = 20
  type     = STRING
  label    = Pick
  list_cmd = $list{$name}
}
action { run:true }
FORM
}
my %def = (
    defsilent => q{command:sh -c 'exit 3'},
    defout    => q{command:sh -c 'echo default-out; exit 1'},
    defgood   => q{command:echo default-fine},
);
for my $name ( sort keys %def ) {
    put( "$objs/$name.form", <<"FORM" );
title { $name }
field {
  id      = VAL
  len     = 30
  type    = STRING
  label   = Value
  default = $def{$name}
}
action { run:true }
FORM
}

plan tests => 16;

my $empty = qr/Nothing to choose from/;

sub drive {
    my ($name) = @_;
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", $name );
    $p->pump(1.2);
    return $p;
}

sub finish {
    my ($p) = @_;
    for ( 1 .. 3 ) { $p->send("\e"); $p->pump(0.3); }
    $p->wait(3);
    return;
}

sub pick {
    my ($name) = @_;
    my $p = drive("ls$name");
    $p->send("\eOQ");
    $p->pump(1.0);
    return $p;
}

{
    my $p = pick('silent');
    like( $p->screen, qr/exit status 3/i, 'a silent failing list command reports exit status 3' );
    $p->send("\e");
    $p->pump(0.8);
    unlike( $p->screen, $empty, '  and no empty-list notice follows' );
    finish($p);
}
{
    my $p = pick('without');
    like( $p->screen, qr/exit status 1/i, 'a failing command that printed lines reports its status' );
    unlike( $p->screen, qr/alpha-line|beta-line/, '  and its output lines are discarded' );
    finish($p);
}
{
    my $p = pick('nomatch');
    like( $p->screen, qr/exit status 1/i, 'grep with no match reports status 1' );
    finish($p);
}
{
    my $p = pick('ortrue');
    like( $p->screen, $empty, '"|| true" gives the Nothing-to-choose-from notice' );
    unlike( $p->screen, qr/exit status/i, '  and no error' );
    finish($p);
}
{
    my $p = pick('good');
    like( $p->screen, qr/one-entry/, 'a successful command lists its entries' );
    like( $p->screen, qr/two-entry/, '  all of them' );
    unlike( $p->screen, qr/exit status/i, '  with no error' );
    finish($p);
}
{
    my $p = pick('jsonfail');
    like( $p->screen, qr/exit status 4/i, 'a failing json(...) command reports its status' );
    unlike( $p->screen, qr/json-entry/, '  and its output is discarded' );
    finish($p);
}
{
    my $p = drive('defsilent');
    like( $p->screen, qr/ERROR!/, 'a silent failing default command gives ERROR!' );
    finish($p);
}
{
    my $p = drive('defout');
    unlike( $p->screen, qr/default-out/, 'a failing default command with output: output not used' );
    finish($p);
}
{
    my $p = drive('defgood');
    like( $p->screen, qr/default-fine/, 'a successful default command fills the field' );
    finish($p);
}

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
