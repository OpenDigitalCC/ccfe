#!/usr/bin/perl
#
# A run: / run(argv): child gets end-of-file on standard input at once.
#
# The child's input used to be a pipe ccfe never wrote to and never closed, so
# a program that read a prompt waited until Ctrl-C.  Here the child reads one
# line and reports what it got: it must finish on its own, having read
# nothing, with the read failing (status 1).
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

sub menu {
    my ( $name, $action ) = @_;
    open( my $fh, '>', "$objs/$name.menu" ) or die "write $name: $!";
    print {$fh} "title { $name }\nitem {\n  id = T\n  descr = go\n  action = $action\n}\n";
    close($fh);
}

my $cmd = q{sh -c 'read x; echo "got[$x] rc=$?"'};
menu( 'shell', "run: $cmd" );
menu( 'argv',  "run(argv): $cmd" );

sub drive {
    my ($name) = @_;
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", $name );
    $p->pump(1.2);
    $p->send("\r");
    $p->pump(2.0);    # no keys sent: the child must end by itself
    my $scr = $p->screen;
    $p->send("\e");
    $p->pump(0.3);
    $p->send("\e");
    $p->pump(0.3);
    return $scr;
}

plan tests => 5;

my $scr = drive('shell');
like( $scr, qr/got\[\] rc=1/, 'run: a child that reads stdin sees end of file' );
like( $scr, qr/Ok/,           '  and the command finished by itself' );

$scr = drive('argv');
like( $scr, qr/got\[\] rc=1/, 'run(argv): a child that reads stdin sees end of file' );
like( $scr, qr/Ok/,           '  and the command finished by itself' );

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
