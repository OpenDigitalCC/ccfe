#!/usr/bin/perl
#
# Paths that used to log Perl warnings (undefined values) and must now stay
# silent, each driven on a pty and checked against the ccfe log with an EMPTY
# known-warnings list (CCFE::Test::LogGate):
#
#   - Esc at a (confirm) prompt: no choice was made, so the action is aborted;
#   - a list entry with no description (the item name alone);
#   - a list_cmd of the form  const:single-val  with no entries at all;
#   - a list that yields nothing, over a field that already holds a value:
#     the value is left alone.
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
plan skip_all => "install failed: $ilog"
  unless $? == 0 && -x "$prefix/bin/ccfe";

my $objs = "$prefix/share/ccfe/objects/ccfe";

sub put {
    my ( $name, $text ) = @_;
    open( my $fh, '>', "$objs/$name" ) or die "write $name: $!";
    print {$fh} $text;
    close $fh;
    return;
}

put( 'escconf.menu', <<'MENU' );
title { Confirm Esc }
item {
  id     = T
  descr  = do it
  action = run(confirm): printf 'RAN_AFTER_ESC\n'
}
MENU

put( 'nodescr.form', <<'FORM' );
title { No description }
field {
  id       = PICK
  len      = 10
  type     = STRING
  label    = Pick
  list_cmd = command:single-val:printf 'alpha\nbeta\n'
}
action { run: printf 'GOT[%s]\n' %{PICK} }
FORM

put( 'noentries.form', <<'FORM' );
title { No entries }
field {
  id       = PICK
  len      = 10
  type     = STRING
  label    = Pick
  default  = const:keepme
  list_cmd = const:single-val
}
action { run:true }
FORM

put( 'emptykeep.form', <<'FORM' );
title { Empty keeps }
field {
  id       = PICK
  len      = 12
  type     = STRING
  label    = Pick
  default  = const:kept-value
  list_cmd = command:single-val:true
}
action { run: printf 'GOT[%s]\n' %{PICK} }
FORM

plan tests => 10;

sub leave {
    my ($pty) = @_;
    for ( 1 .. 3 ) { $pty->send("\e"); $pty->pump(0.3); }
    $pty->wait(3);
    return;
}

# ---- Esc at the confirm prompt ------------------------------------------
{
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'escconf' );
    $p->pump(1.2);
    $p->send("\r");
    $p->pump(0.8);
    like( $p->screen, qr/Confirm and continue|Abort and return/,
        'the confirm prompt opens' );
    $p->send("\e");
    $p->pump(1.0);
    unlike( $p->screen, qr/RAN_AFTER_ESC/, 'Esc at the confirm prompt aborts the action' );
    leave($p);
}
CCFE::Test::LogGate->no_warnings( $prefix, '  ... and logs no warning' );

# ---- a list entry without a description ---------------------------------
{
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'nodescr' );
    $p->pump(1.2);
    $p->send("\eOQ");    # F2: the list
    $p->pump(1.0);
    like( $p->screen, qr/alpha.*beta/s, 'a list of bare names is shown' );
    $p->send("\r");      # pick the first
    $p->pump(0.6);
    $p->send("\r");    # submit
    $p->pump(1.5);
    like( $p->screen, qr/GOT\[alpha\]/, '  and the pick lands in the field' );
    leave($p);
}
CCFE::Test::LogGate->no_warnings( $prefix, '  ... and logs no warning' );

# ---- const:single-val with no entries ------------------------------------
{
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'noentries' );
    $p->pump(1.2);
    $p->send("\eOQ");
    $p->pump(1.0);
    like( $p->screen, qr/Nothing to choose from/, 'an entry-less const list gives the empty-list message' );
    leave($p);
}
CCFE::Test::LogGate->no_warnings( $prefix, '  ... and logs no warning' );

# ---- an empty list leaves the field alone --------------------------------
{
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'emptykeep' );
    $p->pump(1.2);
    $p->send("\eOQ");
    $p->pump(1.0);
    $p->send("\r");    # dismiss the message
    $p->pump(0.6);
    $p->send("\r");    # submit
    $p->pump(1.5);
    like( $p->screen, qr/GOT\[kept-value\]/, 'the field keeps its value after an empty list' );
    leave($p);
}
CCFE::Test::LogGate->no_warnings( $prefix, '  ... and logs no warning' );
