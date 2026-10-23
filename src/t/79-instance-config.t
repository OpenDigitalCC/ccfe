#!/usr/bin/perl
#
# An instance (ccfe run under another name) and its configuration.
#
#   - `theme = NAME` finds <instance>.conf.NAME first and then the shipped
#     ccfe.conf.NAME, so an instance can name a shipped theme; the theme
#     switcher lists the union, each name once.  Under -R the fallback file
#     passes the same trust rule as every config file.
#   - `load_user_objects = no` keeps the per-user object directories out of
#     the search path.  A system config's `no` stays, a user config cannot turn
#     it back on, a reload keeps it, and the default still finds user objects.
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
plan skip_all => 'running as root (write checks are meaningless)' if $> == 0;

my @PREFIXES;

END {
    system( 'chmod', '-R', 'u+w', @PREFIXES ) if @PREFIXES;
}

my $prefix = tempdir( CLEANUP => 1 );
push @PREFIXES, $prefix;
my $log = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install failed: $log" unless $? == 0 && -x "$prefix/bin/ccfe";
plan skip_all => 'no symlink' unless symlink( 'ccfe', "$prefix/bin/ce-ops" );

my $home = $ENV{HOME};
delete $ENV{NO_COLOR};
for my $v (
    qw(CCFE_PREFIX CCFE_ETC_DIR CCFE_BIN_DIR CCFE_LOG_DIR CCFE_MSG_DIR
    CCFE_OBJ_DIR CCFE_THEME_DIR CCFE_KEYMAP_DIR)
  )
{
    delete $ENV{$v};
}

sub put {
    my ( $file, $text, $mode ) = @_;
    my ($dir) = $file =~ m{\A(.*)/[^/]+\z};
    make_path($dir) if defined $dir and !-d $dir;
    open( my $fh, '>', $file ) or die "write $file: $!";
    print {$fh} $text;
    close $fh;
    chmod $mode, $file if defined $mode;
    return;
}

my $objs    = "$prefix/share/ccfe/objects/ce-ops";
my $themes  = "$prefix/share/ccfe/themes";
my $etcconf = "$prefix/etc/ce-ops.conf";
my $userobj = "$ENV{XDG_DATA_HOME}/ccfe/ce-ops";
my $userconf = "$ENV{XDG_CONFIG_HOME}/ccfe/ce-ops.conf";

put( "$objs/probe.menu", <<'MENU' );
title { Probe }
item {
  id     = PICK
  descr  = Pick a theme
  action = theme:
}
item {
  id     = SEARCH
  descr  = Search
  action = search:
}
item {
  id     = RELOAD
  descr  = Reload
  action = reload:
}
MENU
put( "$userobj/usermenu.menu", "title { USERMENU_MARK }\nitem { id=X\n descr=hi\n action=run:true }\n" );

# shipped smit-color paints the menu text cyan (SGR 36); the instance theme
# below paints it magenta (SGR 35), a colour no shipped theme uses.
my $CYAN    = qr/\x1b\[[0-9;]*36[;m]/;
my $MAGENTA = qr/\x1b\[[0-9;]*35[;m]/;
my $MY_THEME = "menu_global {\n  screen_attr = COLOR_PAIR(5)\n  item_attr   = COLOR_PAIR(5)\n}\n";

# Run `ce-ops ARGS`, leave it, and return the pty.
sub run_it {
    my ( $keys, @args ) = @_;
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ce-ops", @args );
    $p->pump(1.2);
    for my $k (@$keys) {
        $p->send( $k->[0] );
        $p->pump( $k->[1] // 0.6 );
    }
    return $p;
}

sub leave {
    my ($p) = @_;
    for ( 1 .. 3 ) { $p->send("\e"); $p->pump(0.2) }
    return;
}

sub shot {
    my (@args) = @_;
    my $p = run_it( [], @args );
    my $raw = $p->raw;
    leave($p);
    return $raw;
}

# Search for ZEBRA-like WORD from the probe menu; return what the search drew.
sub search_for {
    my ( $word, $pre ) = @_;
    my $p = run_it( $pre // [], 'probe' );
    $p->send("\eOB");    # SEARCH
    $p->pump(0.4);
    $p->send("\r");
    $p->pump(0.7);
    $p->send($word);
    $p->pump(0.4);
    my $before = length $p->screen;
    $p->send("\r");
    $p->pump(0.9);
    my $new = substr( $p->screen, $before );
    leave($p);
    return $new;
}

# ---- CX-13: themes -------------------------------------------------------

put( $etcconf, "global {\n  theme = smit-color\n}\n" );
ok( -f "$themes/ccfe.conf.smit-color" && !-e "$themes/ce-ops.conf.smit-color",
    'set-up: the instance has no smit-color theme of its own' );

put( $etcconf, "global {\n  screen_layout = Normal\n}\n" );
unlike( shot('probe'), $CYAN, 'control: without a theme the menu is not cyan' );

put( $etcconf, "global {\n  theme = smit-color\n}\n" );
like( shot('probe'), $CYAN,
    'an instance names a shipped theme: ccfe.conf.smit-color is used' );

put( "$themes/ce-ops.conf.smit-color", $MY_THEME );
my $raw = shot('probe');
like( $raw, $MAGENTA, 'an instance theme of the same name wins' );
unlike( $raw, $CYAN, '  and the shipped one of that name is not also read' );

put( "$themes/ce-ops.conf.opsonly", $MY_THEME );
{
    my $p = run_it( [], 'probe' );
    my $before = length $p->screen;
    $p->send("\r");    # PICK -> the theme list
    $p->pump(1.0);
    my $list = substr( $p->screen, $before );
    leave($p);
    my @hits = $list =~ /smit-color/g;
    is( scalar @hits, 1, 'the theme list shows smit-color once' );
    like( $list, qr/opsonly/, '  the instance-only theme is listed' );
    like( $list, qr/console/, '  a shipped theme is listed' );
    like( $list, qr/opsonly.*smit-color.*console/s,
        '  instance themes come first' );
}
unlink "$themes/ce-ops.conf.opsonly";

# Restricted: the fallback file goes through the trust rule like any config.
{
    unlink "$themes/ce-ops.conf.smit-color";
    system( 'chmod', '-R', 'a-w', "$prefix/etc", "$prefix/share/ccfe/objects" );
    like( shot( '-R', 'probe' ), $CYAN,
        'restricted: a trusted shipped theme is applied through the fallback' );
    system( 'chmod', 'o+w', "$themes/ccfe.conf.smit-color" );
    unlike( shot( '-R', 'probe' ), $CYAN,
        'restricted: a world-writable shipped theme is ignored' );
    system( 'chmod', 'o-w', "$themes/ccfe.conf.smit-color" );
    system( 'chmod', '-R', 'u+w', "$prefix/etc", "$prefix/share/ccfe/objects" );
}

# ---- CX-14: load_user_objects ---------------------------------------------

put( $etcconf, "global {\n  screen_layout = Normal\n}\n" );
unlink $userconf;
like( shot('usermenu'), qr/USERMENU_MARK/, 'default: a user object dir is searched' );
like( search_for('USERMENU_MARK'), qr/usermenu/, '  and found by search' );

put( $etcconf, "global {\n  load_user_objects = yes\n}\n" );
like( shot('usermenu'), qr/USERMENU_MARK/, 'load_user_objects = yes keeps it' );
{
    unlink CCFE::Test::LogGate->log_file($prefix);
    shot( '-d', 'usermenu' );
    my $lf = CCFE::Test::LogGate->log_file($prefix);
    open( my $fh, '<', $lf ) or die "log: $!";
    my $t = do { local $/ = undef; <$fh> };
    close $fh;
    my ($line) = $t =~ /object dirs: ([^\n]*)/;
    $line //= '';
    my @n = $line =~ /\Q$userobj\E(?!\S)/g;
    is( scalar @n, 1, '  and the user dir is on the path once' );
}

put( $etcconf, "global {\n  load_user_objects = no\n}\n" );
unlike( shot('usermenu'), qr/USERMENU_MARK/,
    'system load_user_objects = no: the user object dir is not opened' );
is( search_for('USERMENU_MARK') =~ /usermenu/ ? 1 : 0, 0, '  and not found by search' );

put( $userconf, "global {\n  load_user_objects = yes\n}\n" );
unlike( shot('usermenu'), qr/USERMENU_MARK/,
    '  a user config saying yes does not bring it back' );

# A reload re-reads both and keeps the user dir out.
unlike(
    search_for( 'USERMENU_MARK', [ [ "\eOB", 0.3 ], [ "\eOB", 0.3 ], ["\r", 1.0] , [ " ", 0.6 ], [ "\eOA", 0.3 ], [ "\eOA", 0.3 ] ] ),
    qr/usermenu/,
    '  and a reload keeps it out'
);

# The user config may itself say no.
put( $etcconf, "global {\n  screen_layout = Normal\n}\n" );
put( $userconf, "global {\n  load_user_objects = no\n}\n" );
unlike( shot('usermenu'), qr/USERMENU_MARK/,
    'a user config may say no for itself' );
unlink $userconf;

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );

done_testing();
