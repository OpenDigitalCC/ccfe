#!/usr/bin/perl
#
# Guided builders (ROADMAP M5): the ccfe-build backend and the builder
# menus/forms that drive it.
#
# ccfe-build writes menus/forms/config into the user's XDG directories and
# validates objects with `ccfe -k`.  The builder forms pass field values as
# $CCFE_FIELD_* (injection-safe).  This tests the backend directly, parse-
# checks the shipped builder objects, and drives one builder form on a pty to
# prove the form -> $CCFE_FIELD_* -> ccfe-build -> file flow end to end.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/lib";
use File::Temp qw(tempdir);
use Test::More;

my $src = "$Bin/..";
plan skip_all => 'Curses not installed' unless eval { require Curses; 1 };
plan skip_all => 'no installer' unless -f "$src/install.sh";

my $prefix = tempdir( CLEANUP => 1 );
my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install failed: $log" unless $? == 0 && -x "$prefix/bin/ccfe";

my $bin   = "$prefix/bin";
my $build = "$bin/ccfe-build";
plan skip_all => 'ccfe-build not installed' unless -x $build;

my $data = tempdir( CLEANUP => 1 );
my $cfg  = tempdir( CLEANUP => 1 );

# Run ccfe-build with the builder environment; returns (output, exit).
sub build {
    local @ENV{qw(CCFE_BIN_DIR XDG_DATA_HOME XDG_CONFIG_HOME)} =
      ( $bin, $data, $cfg );
    my $cmd = join ' ', map { "'$_'" } ( $build, @_ );
    my $out = `$cmd 2>&1`;
    return ( $out, $? >> 8 );
}
my $objs = "$data/ccfe/ccfe";

# ---- backend: menu ------------------------------------------------------
my ( $o, $rc ) = build( 'new-menu', 'mymenu', 'My menu' );
is( $rc, 0, 'new-menu exits 0' );
ok( -f "$objs/mymenu.menu", '  menu file written to the XDG data dir' );

( $o, $rc ) = build( 'add-item', 'mymenu', 'DISK', 'Disk usage', 'run:df -h' );
is( $rc, 0, 'add-item exits 0' );
like( $o, qr/OK: menu "mymenu".*1 item/s, '  menu re-validated with the item' );

# ---- backend: form ------------------------------------------------------
( $o, $rc ) = build( 'new-form', 'myform', 'My form' );
is( $rc, 0, 'new-form exits 0' );
( $o, $rc ) = build( 'add-field', 'myform', 'NAME', 'Your name', 'STRING' );
is( $rc, 0, 'add-field exits 0' );
( $o, $rc ) = build( 'set-action', 'myform', 'run:echo hi' );
is( $rc, 0, 'set-action exits 0' );
like( $o, qr/OK: form "myform"/, '  form validates once it has an action' );

# ---- backend: list (used by the F2 dropdowns) --------------------------
( $o, $rc ) = build('list-menus');
like( $o, qr/^mymenu$/m, 'list-menus reports created menus by name' );
( $o, $rc ) = build('list-forms');
like( $o, qr/^myform$/m, 'list-forms reports created forms by name' );

# ---- backend: config ----------------------------------------------------
( $o, $rc ) = build( 'set-config', 'restricted', 'yes' );
is( $rc, 0, 'set-config exits 0' );
my $conf = do { local ( @ARGV, $/ ) = "$cfg/ccfe/ccfe.conf"; <> };
like( $conf, qr/restricted\s*=\s*yes/, '  setting written to the user config' );

# Reset it: with the strengthened `restricted` (system-owned objects only),
# a restricted instance would ignore this test's user-dir builder objects, so
# the later end-to-end test must run unrestricted.
build( 'set-config', 'restricted', 'no' );

# ---- backend: edit-item (change an existing item's description) ---------
build( 'add-item', 'mymenu', 'DISK', 'Old disk text', 'run:df -h' );
build( 'add-item', 'mymenu', 'MEM',  'Memory',        'run:free -h' );
( $o, $rc ) = build( 'edit-item', 'mymenu', 'DISK', 'New disk text' );
is( $rc, 0, 'edit-item exits 0' );
my $menu = do { local ( @ARGV, $/ ) = "$objs/mymenu.menu"; <> };
like( $menu, qr/New disk text/,  '  the targeted item description is updated' );
like( $menu, qr/descr\s*=\s*Memory/, '  a sibling item is left untouched' );
( $o, $rc ) = build( 'edit-item', 'mymenu', 'NOPE', 'x' );
isnt( $rc, 0, '  editing an unknown item id fails' );

# ---- backend: set-var (variables { } block, coexisting with global { }) -
( $o, $rc ) = build( 'set-var', 'DOCKER_DIR', '/srv/docker' );
is( $rc, 0, 'set-var exits 0' );
$conf = do { local ( @ARGV, $/ ) = "$cfg/ccfe/ccfe.conf"; <> };
like( $conf, qr/variables\s*\{[^}]*DOCKER_DIR\s*=\s*\/srv\/docker/s,
    '  variable written into a variables { } block' );
like( $conf, qr/global\s*\{/,
    '  the existing global { } block is preserved (block-aware write)' );

# ---- backend: validation / safety --------------------------------------
( $o, $rc ) = build( 'new-menu', 'bad name!', 'x' );
isnt( $rc, 0, 'an invalid object name is rejected' );

# ---- backend: hardening (traversal, literal values, atomic writes) ------
{
    my $before = scalar( () = glob("$objs/*") );
    for my $v (
        [ 'add-item',   '../evil', 'ID', 'D', 'run:ls' ],
        [ 'edit-item',  '../evil', 'ID', 'D' ],
        [ 'add-field',  '../evil', 'ID', 'L' ],
        [ 'set-action', '../evil', 'run:ls' ],
        [ 'new-form',   '../evil', 'T' ],
        [ 'add-item',   '.hidden', 'ID', 'D', 'run:ls' ],
      )
    {
        ( $o, $rc ) = build(@$v);
        isnt( $rc, 0, "$v->[0] refuses the name \"$v->[1]\"" );
        like( $o, qr/invalid (menu|form) name/, '  with a clear message' );
    }
    ok( !-e "$data/ccfe/evil.menu" && !-e "$data/ccfe/evil.form",
        '  nothing was written outside the object directory' );
    is( scalar( () = glob("$objs/*") ), $before, '  no object was created' );
}

# A backslash sequence in a value stays two literal characters.
( $o, $rc ) = build( 'set-var', 'LIT', 'a\nb\tc' );
is( $rc, 0, 'set-var with a backslash value exits 0' );
$conf = do { local ( @ARGV, $/ ) = "$cfg/ccfe/ccfe.conf"; <> };
like( $conf, qr/^\s*LIT\s*=\s*a\\nb\\tc$/m,
    '  the value keeps its backslashes (not turned into a newline or tab)' );
unlike( $conf, qr/^b/m, '  no line was injected into the config' );

( $o, $rc ) = build( 'edit-item', 'mymenu', 'MEM', 'x\ny' );
is( $rc, 0, 'edit-item with a backslash value exits 0' );
$menu = do { local ( @ARGV, $/ ) = "$objs/mymenu.menu"; <> };
like( $menu, qr/descr\s+=\s+x\\ny$/m, '  the description keeps a literal \n' );

# A real line break in a value is refused (it would start a new line).
( $o, $rc ) = build( 'set-var', 'NL', "a\nglobal {" );
isnt( $rc, 0, 'a value holding a line break is refused' );
like( $o, qr/single line/, '  with a clear message' );

# A change that fails `ccfe -k` leaves the file byte-identical.
{
    my $file = "$objs/myform.form";
    my $was = do { local ( @ARGV, $/ ) = $file; <> };
    ( $o, $rc ) = build( 'add-field', 'myform', 'BAD', 'Bad', 'NOSUCHTYPE' );
    isnt( $rc, 0, 'a field the checker rejects fails the command' );
    like( $o, qr/ERROR: form "myform"/, '  and the checker message is shown' );
    my $now = do { local ( @ARGV, $/ ) = $file; <> };
    is( $now, $was, '  the original form is byte-identical' );
    ok( !glob("$objs/.stage.*"), '  no staging directory is left behind' );
}

# The user config is private.
is( sprintf( '%04o', ( stat "$cfg/ccfe/ccfe.conf" )[2] & 07777 ),
    '0600', 'the user config is mode 0600' );

# ---- backend: show-config and list --------------------------------------
( $o, $rc ) = build('show-config');
is( $rc, 0, 'show-config exits 0' );
like( $o, qr/^# \Q$cfg\E\/ccfe\/ccfe\.conf$/m, '  names the config file' );
like( $o, qr/LIT\s*=\s*a\\nb/, '  prints its contents' );

( $o, $rc ) = build('list');
is( $rc, 0, 'list exits 0' );
like( $o, qr/^Objects in \Q$objs\E:$/m, '  names the object directory' );
like( $o, qr/^mymenu\.menu$/m, '  lists the menus' );
like( $o, qr/^myform\.form$/m, '  and the forms' );
like( $o, qr/^Config: \Q$cfg\E\/ccfe\/ccfe\.conf$/m, '  and the config path' );

# ---- backend: restricted mode refuses every writing verb ----------------
{
    local $ENV{CCFE_RESTRICTED} = 1;
    my $menu_was = do { local ( @ARGV, $/ ) = "$objs/mymenu.menu"; <> };
    for my $v (
        [ 'new-menu',   'rmenu', 'T' ],
        [ 'add-item',   'mymenu', 'RID', 'D', 'run:ls' ],
        [ 'edit-item',  'mymenu', 'MEM', 'changed' ],
        [ 'new-form',   'rform', 'T' ],
        [ 'add-field',  'myform', 'RID', 'L' ],
        [ 'set-action', 'myform', 'run:ls' ],
        [ 'set-config', 'restricted', 'no' ],
        [ 'set-var',    'RV', 'x' ],
        [ 'chown',      'mymenu', 'root' ],
      )
    {
        ( $o, $rc ) = build(@$v);
        isnt( $rc, 0, "restricted: $v->[0] is refused" );
        like( $o, qr/not permitted in restricted mode/, '  with a clear message' );
    }
    my $menu_now = do { local ( @ARGV, $/ ) = "$objs/mymenu.menu"; <> };
    is( $menu_now, $menu_was, '  and nothing was written' );
    ok( !-e "$objs/rmenu.menu" && !-e "$objs/rform.form", '  no object was created' );
    ( $o, $rc ) = build('show-config');
    is( $rc, 0, 'restricted: show-config still works' );
    ( $o, $rc ) = build('list');
    is( $rc, 0, 'restricted: list still works' );
}

# ---- shipped builder objects parse -------------------------------------
for my $name (
    'builder',           'builder.d/newmenu',
    'builder.d/additem', 'builder.d/edititem',
    'builder.d/newform', 'builder.d/addfield',
    'builder.d/finishform', 'builder.d/settings',
    'config',               'config.d/layout',
    'config.d/behaviour',   'config.d/shell',
    'config.d/variable'
  )
{
    my $out = `"$bin/ccfe" -k "$name" 2>&1`;
    is( $? >> 8, 0, "builder object '$name' parses" );
}

# The fields the backend needs are marked required, so the form blocks an
# empty submit (a clear "cannot be empty") instead of the backend erroring.
my $additem = do {
    local ( @ARGV, $/ ) =
      "$prefix/share/ccfe/objects/ccfe/builder.d/additem.form";
    <>;
};
my @req = $additem =~ /^\s*required\s*=\s*YES/mig;
is( scalar @req, 4, 'add-item form marks its required fields' );

# ---- end-to-end: drive a builder form on a pty -------------------------
SKIP: {
    require CCFE::Test::Pty;
    my $why = CCFE::Test::Pty->skip_reason;
    skip( $why, 1 ) if $why;
    local @ENV{qw(XDG_DATA_HOME XDG_CONFIG_HOME)} = ( $data, $cfg );
    my $pty =
      CCFE::Test::Pty->spawn( 80, 24, "$bin/ccfe", 'builder.d/newmenu' );
    $pty->pump(1.5);
    $pty->send('viapty');    # MENUNAME
    $pty->pump(0.5);
    $pty->send("\r");        # submit -> runs ccfe-build new-menu
    $pty->pump(1.5);
    $pty->send('q');
    $pty->pump(0.3);
    $pty->send("\033");
    $pty->pump(0.3);
    $pty->send("\033");
    $pty->wait(3);
    ok( -f "$objs/viapty.menu",
        'a builder form created a menu end-to-end (form -> CCFE_FIELD_* -> ccfe-build)'
    );
}

done_testing();
