#!/usr/bin/perl
#
# An instance's own configuration, and a restricted instance an ordinary
# account can try.
#
# install-instance used to write a config of its own (restricted = yes or no
# and nothing else) on every run, so an instance with settings had to copy its
# file over the generated one after each install.  It now installs the
# instance's configuration: --conf FILE, else NAME.conf in the tree.  What that
# file says about restricted mode and what the command says must agree.
#
# Restricted mode trusts only what root or the owner of the ccfe program owns,
# so the test suite of a menu tree, run by an ordinary account against the
# system ccfe, could not start a restricted session.  test-instance makes a
# private copy of the program tree with the instance installed in it; the
# session it gives is the real one -- the allowlist is enforced by ccfe itself.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/lib";
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use Test::More;

my $src = "$Bin/..";

use CCFE::Test::Pty;
CCFE::Test::Pty->require_pty;
plan skip_all => 'Curses not installed' unless eval { require Curses; 1 };
plan skip_all => 'no installer'         unless -f "$src/install.sh";
plan skip_all => 'running as root (test-instance is for an ordinary account)'
  if $> == 0;

my $prefix = tempdir( CLEANUP => 1 );
my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install failed: $log" unless $? == 0 && -x "$prefix/bin/ccfe";
my $build = "$prefix/bin/ccfe-build";

my $home = $ENV{HOME};
delete @ENV{qw(CCFE_PREFIX CCFE_ETC_DIR CCFE_LOG_DIR CCFE_MSG_DIR CCFE_OBJ_DIR
  CCFE_THEME_DIR CCFE_KEYMAP_DIR CCFE_RESTRICTED)};
$ENV{CCFE_BIN_DIR} = "$prefix/bin";

plan tests => 27;

sub put {
    my ( $file, $text ) = @_;
    my ($dir) = $file =~ m{\A(.*)/[^/]+\z};
    make_path($dir) if defined $dir and !-d $dir;
    open( my $fh, '>', $file ) or die "write $file: $!";
    print {$fh} $text;
    close $fh;
    return;
}

sub slurp {
    my ($file) = @_;
    open( my $fh, '<', $file ) or return;
    local $/ = undef;
    return scalar <$fh>;
}

sub build {
    my @args = @_;
    my $out  = `"$build" @args 2>&1`;
    return ( $out, $? >> 8 );
}

sub menu {
    my ( $file, $title, $action ) = @_;
    return put( $file,
        "title { $title }\nitem {\n  id = T\n  descr = go\n  action = $action\n}\n" );
}

my $work = tempdir( CLEANUP => 1 );
my $objs = "$home/.local/share/ccfe";
my $cfg  = "$home/.config/ccfe";

# ---- the instance's own configuration (user scope) -----------------------

my $tree = "$work/desk";
menu( "$tree/desk.menu", 'Desk', 'run: echo desk' );
my $own = "# the desk instance\nglobal {\n  restricted = no\n}\nvariables {\n  DESK_GREETING = hello\n}\n";
put( "$tree/desk.conf", $own );

my ( $out, $rc ) = build( 'install-instance', 'desk', '--from', $tree );
is( $rc, 0, 'a tree with its own NAME.conf installs' ) or diag $out;
is( slurp("$cfg/desk.conf"), $own, 'NAME.conf from the tree is installed as it is' );
ok( !-e "$objs/desk/desk.conf", 'and is not left among the objects' );
like( $out, qr/from \Q$tree\E\/desk\.conf/, 'the report names where the config came from' );

( $out, $rc ) = build( 'install-instance', 'desk', '--from', $tree );
is( slurp("$cfg/desk.conf"), $own, 'running it again keeps the settings' );

my $other = "global {\n  restricted = no\n}\nvariables {\n  DESK_GREETING = other\n}\n";
put( "$work/other.conf", $other );
( $out, $rc ) =
  build( 'install-instance', 'desk', '--from', $tree, '--conf', "$work/other.conf" );
is( slurp("$cfg/desk.conf"), $other, '--conf FILE wins over NAME.conf in the tree' );

# Without either, the minimal config is written as before.
my $bare = "$work/bare";
menu( "$bare/bare.menu", 'Bare', 'run: echo bare' );
( $out, $rc ) = build( 'install-instance', 'bare', '--from', $bare );
like( slurp("$cfg/bare.conf") // '', qr/^global \{\n  restricted = no\n\}$/m,
    'a tree with no config still gets the minimal one' );

# The file and the command must agree about restricted mode.
put( "$work/locked.conf", "global {\n  restricted = yes\n}\n" );
( $out, $rc ) =
  build( 'install-instance', 'lock', '--from', $bare, '--conf', "$work/locked.conf" );
isnt( $rc, 0, 'a config that sets restricted = yes is refused without --restricted' );
like( $out, qr/sets restricted = yes: install it with --system --restricted/,
    'and the message says what to do' );
ok( !-e "$cfg/lock.conf" && !-e "$objs/lock", 'nothing was installed' );

put( "$work/junk.conf", "this is not a configuration\n" );
( $out, $rc ) =
  build( 'install-instance', 'junk', '--from', $bare, '--conf', "$work/junk.conf" );
isnt( $rc, 0, 'a file that is not a configuration is refused' );
like( $out, qr/is not a ccfe configuration/, 'and the message says so' );

( $out, $rc ) =
  build( 'install-instance', 'gone', '--from', $bare, '--conf', "$work/absent.conf" );
isnt( $rc, 0, 'a missing --conf file is refused' );

# ---- a restricted instance an ordinary account can try -------------------

my $ops = "$work/ops";
menu( "$ops/ops.menu",    'Ops',     'run: echo ops-start' );
menu( "$ops/allowed.menu", 'Allowed', 'run: echo allowed-ok' );
menu( "$ops/denied.menu",  'Denied',  'run: id -u' );
put( "$ops/ops.conf",
    "global {\n  restricted = yes\n  restricted_allow = echo\n}\n" );

my $sand = tempdir( CLEANUP => 1 );
END {
    system( 'chmod', '-R', 'u+w', $sand ) if defined $sand and -d $sand;
}

( $out, $rc ) = build( 'test-instance', 'ops', '--from', $ops, '--in', $sand );
isnt( $rc, 0, 'test-instance: restricted = yes in the config needs --restricted' );
is_deeply( [ glob("$sand/etc/ops.*") ], [], 'and no instance was installed in the copy' );

my $sand2 = tempdir( CLEANUP => 1 );
( $out, $rc ) =
  build( 'test-instance', 'ops', '--from', $ops, '--in', $sand2, '--restricted' );
is( $rc, 0, 'test-instance installs a restricted instance in a private copy' )
  or diag $out;
ok( -x "$sand2/bin/ccfe" && -l "$sand2/bin/ops", 'the copy holds ccfe and the instance link' );
like( slurp("$sand2/etc/ops.conf") // '', qr/restricted_allow = echo/,
    'with the instance configuration' );
like( $out, qr{run it:\s+\Q$sand2\E/bin/ops}, 'and the report says how to run it' );
ok( !-e "$home/.local/bin/ops" && !-e "$cfg/ops.conf",
    'nothing was installed outside the copy' );

sub drive {
    my ($menu) = @_;
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$sand2/bin/ops", $menu );
    $p->pump(1.2);
    $p->send("\r");
    $p->pump(1.3);
    my $scr = $p->screen;
    for my $key ( "\r", ' ', "\e", "\e" ) {
        $p->send($key);
        $p->pump(0.3);
    }
    return $scr;
}

my $scr = drive('allowed');
like( $scr, qr/allowed-ok.*ES=0/s, 'in it, an allowlisted program runs' );
$scr = drive('denied');
like( $scr, qr/not permitted here/, 'and one that is not allowlisted is refused by ccfe itself' );
unlike( $scr, qr/ES=0/, 'without running' );

( $out, $rc ) =
  build( 'test-instance', 'ops', '--from', $ops, '--in', $sand2, '--restricted' );
isnt( $rc, 0, 'a directory that is not empty is refused' );
like( $out, qr/is not empty/, 'and the message says so' );

# A copy under a directory others can write is not one restricted mode trusts.
my $loose = tempdir( CLEANUP => 1 );
chmod 0777, $loose;
( $out, $rc ) = build( 'test-instance', 'ops', '--from', $ops, '--in', "$loose/copy",
    '--restricted' );
isnt( $rc, 0, 'a copy below a directory others can write is refused' );
like( $out, qr/not trusted/, 'and the message says it is not trusted' );
