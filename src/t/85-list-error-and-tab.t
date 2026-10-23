#!/usr/bin/perl
#
# Two pick-list details:
#  - a list command that fails (or answers invalid JSON) shows its error and
#    nothing more: the "Nothing to choose from yet" notice is for a list that
#    is really empty, and still appears for one;
#  - the Tab key on a field whose list_cmd is a json(...) source is recognised
#    as a command list (not logged as an unknown list type, no beep).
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

put( "$prefix/broken.json", '{"agents":[{"name":' );
put( "$prefix/good.json",   '[{"name":"web-01"},{"name":"db-01"}]' );

my %list = (
    failing => 'command:single-val:sh -c "echo list-boom >&2; exit 3"',
    badjson => "json(value=name):cat $prefix/broken.json",
    empty   => 'command:single-val:true',
    goodjs  => "json(value=name):cat $prefix/good.json",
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

plan tests => 9;

my $empty = qr/Nothing to choose from/;

sub drive {
    my ( $name, @extra ) = @_;
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", @extra, "ls$name" );
    $p->pump(1.2);
    return $p;
}

sub finish {
    my ($p) = @_;
    for ( 1 .. 3 ) { $p->send("\e"); $p->pump(0.3); }
    $p->wait(3);
    return;
}

# ---- failing commands show only their error ------------------------------
{
    my $p = drive('failing');
    $p->send("\eOQ");
    $p->pump(1.0);
    like( $p->screen, qr/list-boom/, 'a failing list command shows its error' );
    $p->send("\e");
    $p->pump(1.0);
    unlike( $p->screen, $empty, '  and no empty-list notice after it' );
    finish($p);
}
{
    my $p = drive('badjson');
    $p->send("\eOQ");
    $p->pump(1.0);
    like( $p->screen, qr/JSON|json/, 'invalid JSON shows its error' );
    $p->send("\e");
    $p->pump(1.0);
    unlike( $p->screen, $empty, '  and no empty-list notice after it' );
    finish($p);
}
{
    my $p = drive('empty');
    $p->send("\eOQ");
    $p->pump(1.0);
    like( $p->screen, $empty, 'a list that really is empty still says so' );
    finish($p);
}

# ---- Tab on a json(...) list field ----------------------------------------
{
    my $h = tempdir( CLEANUP => 1 );
    local @ENV{qw(HOME XDG_STATE_HOME)} = ( $h, "$h/.local/state" );
    my $p = drive( 'goodjs', '-d' );
    my $before = () = $p->raw =~ /\a/g;
    $p->send("\t");
    $p->pump(0.8);
    my $after = () = $p->raw =~ /\a/g;
    is( $after, $before, 'Tab on a json(...) list field does not beep' );
    finish($p);
    my $text = do {
        open( my $in, '<', "$h/.local/state/ccfe/ccfe.log" ) or die "log: $!";
        local $/;
        <$in>;
    };
    unlike( $text, qr/unknown list_cmd action\/type/,
        '  and it is not logged as an unknown list type' );
    like( $text, qr/not cycled with the Tab key/, '  but as a list that is picked, not cycled' );
}

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
