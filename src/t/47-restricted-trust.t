#!/usr/bin/perl
#
# Restricted mode trusts only what the user cannot have shaped.
#
# `-w` is no proof: the owner of a file or directory can chmod it read-only,
# so a user config that says `restricted = no` (mode 0444) or a user object dir
# (mode 0555) used to be read under -R.  Under restricted mode now:
#   - only root-owned (here: the installing user's, standing in for root),
#     non-group/world-writable config files and object dirs are read; the XDG
#     and ~/.ccfe locations are skipped outright;
#   - -R wins over a config that says `restricted = no`;
#   - CCFE_*_DIR environment overrides are ignored;
#   - a configuration reload keeps all of that.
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

# The installed tree stands in for a root-owned one: make it read-only to
# everyone (the old `-w` test then cannot tell it from a system tree).
sub lock_prefix {
    my ($prefix) = @_;
    system( 'chmod', '-R', 'a-w', "$prefix/etc", "$prefix/share/ccfe/objects" );
    return $prefix;
}

END {
    system( 'chmod', '-R', 'u+w', @PREFIXES ) if @PREFIXES;
}

sub install_prefix {
    my $prefix = tempdir( CLEANUP => 1 );
    my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
    die "install failed: $log" unless $? == 0 && -x "$prefix/bin/ccfe";
    push @PREFIXES, $prefix;
    return $prefix;
}

sub put {
    my ( $file, $text, $mode, $append ) = @_;
    open( my $fh, $append ? '>>' : '>', $file ) or die "write $file: $!";
    print {$fh} $text;
    close $fh;
    chmod $mode, $file if defined $mode;
    return;
}

sub shot {
    my ( $prefix, @args ) = @_;
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", @args );
    $p->pump(1.4);
    my $s = $p->screen;
    $p->send("\e");
    $p->pump(0.2);
    return $s;
}

sub log_text {
    my ($prefix) = @_;
    my $file = CCFE::Test::LogGate->log_file($prefix);
    return '' unless -f $file;
    open( my $fh, '<', $file ) or return '';
    local $/ = undef;
    my $t = <$fh>;
    close $fh;
    return $t // '';
}

sub clear_log {
    my ($prefix) = @_;
    unlink CCFE::Test::LogGate->log_file($prefix);
    return;
}

# A hostile HOME: a read-only user config that turns restricted off, and a
# user object dir made read-only with an escape menu in it.
my $home = tempdir( CLEANUP => 1 );
local $ENV{HOME} = $home;
delete $ENV{XDG_CONFIG_HOME};
delete $ENV{XDG_DATA_HOME};
for my $v (qw(CCFE_PREFIX CCFE_ETC_DIR CCFE_BIN_DIR CCFE_LOG_DIR CCFE_MSG_DIR
  CCFE_OBJ_DIR CCFE_THEME_DIR CCFE_KEYMAP_DIR)) {
    delete $ENV{$v};
}
make_path("$home/.config/ccfe");
put( "$home/.config/ccfe/ccfe.conf", "global {\n  restricted = no\n}\n", 0444 );
make_path("$home/.local/share/ccfe/ccfe");
put( "$home/.local/share/ccfe/ccfe/escape.menu",
    "title { ESCAPE_HATCH }\nitem { id=X\n descr=pwn\n action=run:id }\n" );
chmod 0555, "$home/.local/share/ccfe/ccfe";


# ---- 1. system config says restricted; the user config is read-only ----
my $locked = install_prefix();
put( "$locked/etc/ccfe.conf", "\nglobal {\n  restricted = yes\n}\n", undef, 1 );
lock_prefix($locked);

unlike( shot( $locked, 'demo' ), qr/F7Shell/,
    'system restricted + read-only user config (restricted=no): still restricted' );
unlike( shot( $locked, '-R', 'demo' ), qr/F7Shell/,
    '-R + system restricted + read-only user config: still restricted' );
unlike( shot( $locked, 'escape' ), qr/ESCAPE_HATCH/,
    'a read-only (0555) user object dir is not loaded under restricted' );

# ---- 2. -R alone, no system restricted setting --------------------------
my $plain = install_prefix();

# -d is refused under -R unless the (trusted) configuration permits it; these
# two prefixes permit it so the debug trace can show what was read.
put( "$plain/etc/ccfe.conf", "\nglobal {\n  permit_debug = yes\n}\n", undef, 1 );
lock_prefix($plain);
unlike( shot( $plain, '-R', 'demo' ), qr/F7Shell/,
    '-R + read-only user config (restricted=no): restricted stays on' );
unlike( shot( $plain, '-R', 'escape' ), qr/ESCAPE_HATCH/,
    '-R: a read-only user object dir is not loaded' );

clear_log($plain);
shot( $plain, '-d', '-R', 'demo' );
my $lg = log_text($plain);
like( $lg, qr/RESTRICTED mode ON/, '-R logs that restricted mode is on' );
unlike( $lg, qr/load \Q$home\E\S*ccfe\.conf/,
    '-R never reads the user config' );

# ---- 3. -R beats a trusted config that says restricted = no -------------
my $soft = install_prefix();
put( "$soft/etc/ccfe.conf", "\nglobal {\n  restricted = no\n}\n", undef, 1 );
lock_prefix($soft);
unlike( shot( $soft, '-R', 'demo' ), qr/F7Shell/,
    '-R is forced back on after a trusted config says restricted = no' );
like( shot( $soft, 'demo' ), qr/F7Shell/,
    'control: without -R the same config leaves restricted off' );

# ---- 4. -R with no config to read at all: no warnings -------------------
my $bare = install_prefix();
unlink "$bare/etc/ccfe.conf";
lock_prefix($bare);
clear_log($bare);
shot( $bare, '-R', 'demo' );
CCFE::Test::LogGate->no_warnings( $bare,
    '-R with every config file skipped logs no Perl warnings' );

# ---- 5. CCFE_*_DIR overrides are ignored under -R ------------------------
my $env = install_prefix();
put( "$env/etc/ccfe.conf", "\nglobal {\n  permit_debug = yes\n}\n", undef, 1 );
lock_prefix($env);
my $evil   = tempdir( CLEANUP => 1 );
my $marker = "$evil/MSG_CODE_RAN";
make_path( "$evil/obj/ccfe", "$evil/etc", "$evil/msg/C" );
put( "$evil/obj/ccfe/envmenu.menu",
    "title { ENVOBJ_MARK }\nitem { id=X\n descr=pwn\n action=run:id }\n" );
put( "$evil/etc/ccfe.conf", "global {\n  restricted = no\n}\n", 0444 );
put( "$evil/msg/C/ccfe", <<"MSG", 0444 );
KEY_F4_LABEL = "PWNBACK"
NULL_LIST_MSG = "x"; system("touch $marker")
MSG
chmod 0555, "$evil/obj/ccfe", "$evil/obj", "$evil/etc", "$evil/msg/C",
  "$evil/msg";
{
    local $ENV{CCFE_OBJ_DIR} = "$evil/obj";
    unlike( shot( $env, '-R', 'envmenu' ), qr/ENVOBJ_MARK/,
        'CCFE_OBJ_DIR is ignored under -R' );
}
{
    local $ENV{CCFE_MSG_DIR} = "$evil/msg";
    my $s = shot( $env, '-R', 'demo' );
    unlike( $s, qr/PWNBACK/, 'CCFE_MSG_DIR is ignored under -R' );
    ok( !-e $marker, 'a message file under CCFE_MSG_DIR is never run as code' );
}
{
    local $ENV{CCFE_ETC_DIR} = "$evil/etc";
    clear_log($env);
    shot( $env, '-d', '-R', 'demo' );
    unlike( log_text($env), qr/load \Q$evil\E/,
        'CCFE_ETC_DIR is ignored under -R' );
}

# Restricted by the (system) configuration rather than -R: the overrides had
# already been used to find files by then, so ccfe restarts without them.
{
    local $ENV{CCFE_OBJ_DIR} = "$evil/obj";
    unlike( shot( $locked, 'envmenu' ), qr/ENVOBJ_MARK/,
        'config-restricted: CCFE_OBJ_DIR is ignored too' );
    my $s = do {
        local $ENV{CCFE_MSG_DIR} = "$evil/msg";
        shot( $locked, 'demo' );
    };
    unlike( $s, qr/PWNBACK/, 'config-restricted: CCFE_MSG_DIR is ignored too' );
    ok( !-e $marker, '  and no message file was run' );
    like( $s, qr/demo/, '  and the session still starts (restart worked)' );
}

# ---- 6. reload keeps the object-dir restriction -------------------------
my $rl = install_prefix();
put( "$rl/share/ccfe/objects/ccfe/rl.menu", <<'MENU' );
title { Reload test }
item {
  id     = SEARCH
  descr  = Search
  action = search:
}
item {
  id     = RELOAD
  descr  = Reload configuration
  action = reload:
}
MENU
lock_prefix($rl);
my $uobj = tempdir( CLEANUP => 1 );
local $ENV{HOME} = $uobj;
make_path("$uobj/.local/share/ccfe/ccfe");
put( "$uobj/.local/share/ccfe/ccfe/zzescape.menu",
    "title { ZZSEARCHMARK }\nitem { id=X\n descr=pwn\n action=run:id }\n" );

sub search_after {
    my ($do_reload) = @_;
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$rl/bin/ccfe", '-R', 'rl' );
    $p->pump(1.4);
    if ($do_reload) {
        $p->send("\eOB");
        $p->pump(0.4);
        $p->send("\r");    # reload:
        $p->pump(0.9);
        $p->send("\r");    # dismiss the pop-up
        $p->pump(0.6);
        $p->send("\eOA");
        $p->pump(0.4);
    }
    $p->send("\r");        # search:
    $p->pump(0.7);
    $p->send("ZZSEARCHMARK\r");
    $p->pump(1.3);
    my $s = $p->screen;
    $p->send("\e") for 1 .. 4;
    $p->pump(0.3);
    return $s;
}
unlike( search_after(0), qr/zzescape\s+\[menu\]/,
    'control: a user menu is not found by search under -R' );
unlike( search_after(1), qr/zzescape\s+\[menu\]/,
    'after "reload configuration" the user menu is still not searched' );

CCFE::Test::LogGate->no_warnings( $rl, 'no Perl warnings in the ccfe log' );
CCFE::Test::LogGate->no_warnings( $locked, 'no Perl warnings (locked prefix)' );

done_testing;
