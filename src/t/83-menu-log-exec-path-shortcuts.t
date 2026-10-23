#!/usr/bin/perl
#
# Three small behaviours of menu items and the command line:
#  - a menu item's run(log) writes the same record a form's does (date, screen,
#    command); an item without (log) writes none;
#  - exec: gets the PATH run: and system: get (the built-ins plus the
#    configuration's `path`), not the caller's;
#  - `ccfe -s` marks a shortcut from the legacy ~/.ccfe tree with `~`, as it
#    does one from the XDG data directory.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/lib";
use File::Temp qw(tempdir);
use File::Path qw(make_path);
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
    my ( $file, $text ) = @_;
    open( my $fh, '>', $file ) or die "write $file: $!";
    print {$fh} $text;
    close($fh);
    return;
}

put( "$objs/logmenu.menu", <<'MENU' );
title { Log menu }
item {
  id     = L
  descr  = logged item
  action = run(log): echo LOGGED-MARK
}
item {
  id     = Q
  descr  = quiet item
  action = run: echo QUIET-MARK
}
MENU

put( "$objs/logform.form", <<'FORM' );
title { Log form }
field {
  id    = USER
  len   = 20
  type  = STRING
  label = User
}
action { run(log): echo FORM-MARK-%{USER} }
FORM

# A program only the configuration's `path` knows.
my $bindir = "$prefix/extra-bin";
make_path($bindir);
put( "$bindir/ccfe-only-here", "#!/bin/sh\necho EXEC-FOUND-ON-CCFE-PATH\n" );
chmod 0755, "$bindir/ccfe-only-here";
put( "$objs/execpath.menu", <<'MENU' );
title { Exec path }
item {
  id     = X
  descr  = exec the extra program
  action = exec:ccfe-only-here
}
MENU

open( my $cf, '>>', "$prefix/etc/ccfe.conf" ) or die $!;
print {$cf} "\nglobal {\n  path = $bindir\n}\n";
close($cf);

plan tests => 13;

sub fresh_home {
    my $h = tempdir( CLEANUP => 1 );
    @ENV{qw(HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME XDG_STATE_HOME)} =
      ( $h, "$h/.config", "$h/.local/share", "$h/.cache", "$h/.local/state" );
    return $h;
}

sub slurp {
    my ($f) = @_;
    open( my $in, '<', $f ) or return '';
    local $/;
    my $t = <$in>;
    close($in);
    return $t;
}

sub leave {
    my ($pty) = @_;
    for ( 1 .. 3 ) { $pty->send("\e"); $pty->pump(0.3); }
    $pty->wait(3);
    return;
}

# ---- O-1: a menu item's (log) --------------------------------------------
{
    my $h   = fresh_home();
    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'logmenu' );
    $pty->pump(1.3);
    $pty->send("\r");    # the logged item
    $pty->pump(1.5);
    like( $pty->screen, qr/LOGGED-MARK/, 'the logged item ran' );
    $pty->send("\e");
    $pty->pump(0.5);
    $pty->send("\eOB");
    $pty->pump(0.4);
    $pty->send("\r");    # the quiet item
    $pty->pump(1.5);
    like( $pty->screen, qr/QUIET-MARK/, 'the item without (log) ran' );
    leave($pty);

    my $text = slurp("$h/.local/state/ccfe/ccfe.log");
    like( $text, qr/SCREEN:\s+logged item\s+\[logmenu\]/,
        'a menu item with (log) records the screen' );
    like( $text, qr/DATE  : \d\d\/\d\d\/\d{4}/, '  and the date' );
    like( $text, qr/^\s*echo LOGGED-MARK$/m,       '  and the command' );
    unlike( $text, qr/QUIET-MARK/, 'an item without (log) records nothing' );
    CCFE::Test::LogGate->no_warnings( "$h/.local/state/ccfe/ccfe.log",
        'no Perl warnings in the log' );
}
{
    my $h   = fresh_home();
    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'logform' );
    $pty->pump(1.3);
    $pty->send("zed");
    $pty->pump(0.4);
    $pty->send("\r");
    $pty->pump(1.5);
    leave($pty);
    like( slurp("$h/.local/state/ccfe/ccfe.log"),
        qr/SCREEN: Log form\s+\[logform\].*\necho FORM-MARK-'?zed/s,
        'a form action with (log) still records the same header and command' );
}

# ---- O-3: exec: uses ccfe's PATH -----------------------------------------
{
    my $h   = fresh_home();
    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'execpath' );
    $pty->pump(1.3);
    $pty->send("\r");
    $pty->pump(1.5);
    like( $pty->screen, qr/EXEC-FOUND-ON-CCFE-PATH/,
        'exec: finds a program that only the configuration path holds' );
    unlike( $pty->screen, qr/NOT FOUND|not found or not executable/i,
        '  with no not-found pop-up' );
    $pty->wait(3);
}

# ---- O-2: -s marks legacy ~/.ccfe shortcuts ------------------------------
{
    my $h = fresh_home();
    make_path( "$h/.local/share/ccfe/ccfe", "$h/.ccfe/ccfe" );
    put( "$h/.local/share/ccfe/ccfe/xdgmenu.menu", "title { XDG one }\n" );
    put( "$h/.ccfe/ccfe/oldmenu.menu",             "title { Legacy one }\n" );
    my $out = `"$prefix/bin/ccfe" -s 2>&1`;
    like( $out, qr/xdgmenu~\s+XDG one/,     '-s marks an XDG data-dir shortcut' );
    like( $out, qr/oldmenu~\s+Legacy one/,  '-s marks a legacy ~/.ccfe shortcut' );
    unlike( $out, qr/logmenu~/, '  and not a system one' );
}
