#!/usr/bin/perl
#
# `ccfe-build install-instance NAME --from DIR` installs a menu tree kept in
# another repository as its own CCFE instance: it checks the tree with
# `ccfe -k -W` first (a tree that fails installs nothing), copies it under the
# instance name, writes NAME.conf, links NAME to the ccfe program (which then
# opens the tree's NAME.menu), replaces the objects when run again and takes
# away exactly what it made on `uninstall-instance`.  --system needs root (the
# test asserts the refusal); `check-trusted` is the restricted-mode trust rule
# the system install is checked with.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/lib";
use File::Find ();
use File::Path qw(make_path);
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
my $bin   = "$prefix/bin/ccfe";
my $build = "$prefix/bin/ccfe-build";

# The hermetic HOME CCFE::Test::Pty set up.
my $home = $ENV{HOME};
delete @ENV{qw(CCFE_PREFIX CCFE_ETC_DIR CCFE_LOG_DIR CCFE_MSG_DIR CCFE_OBJ_DIR
  CCFE_THEME_DIR CCFE_KEYMAP_DIR CCFE_RESTRICTED)};
$ENV{CCFE_BIN_DIR} = "$prefix/bin";    # as ccfe sets it for its children

sub put {
    my ( $file, $text ) = @_;
    my ($dir) = $file =~ m{\A(.*)/[^/]+\z};
    make_path($dir) if defined $dir and !-d $dir;
    open( my $fh, '>', $file ) or die "write $file: $!";
    print {$fh} $text;
    close $fh;
    return;
}

sub build {
    my @args = @_;
    my $out  = `"$build" @args 2>&1`;
    return ( $out, $? >> 8 );
}

# Every path under $home, with its type and a link's target, as one string.
sub snapshot {
    my @all;
    File::Find::find(
        {
            no_chdir => 1,
            wanted   => sub {
                return if $File::Find::name eq $home;
                my $n = $File::Find::name;
                $n =~ s/^\Q$home\E//;
                return if $n =~ m{^/\.local(?:/state.*)?$};    # ccfe's own log
                my $t = -l $File::Find::name ? 'l ' . readlink($File::Find::name)
                  : -d _                     ? 'd'
                  :                            'f';
                push @all, "$t $n";
            },
        },
        $home
    );
    return join( "\n", sort @all );
}

sub menu_tree {
    my ( $dir, $title, @extra ) = @_;
    put( "$dir/ops.menu", <<"M" );
title {
  $title
}
item {
  id     = DF
  descr  = Disk free
  action = run:df -h
}
item {
  id     = FORM
  descr  = A form
  action = form:ops.d/pick
}
M
    put( "$dir/ops.d/pick.form", <<'F' );
title {
  Pick one
}
field {
  id    = WHO
  len   = 10
  type  = STRING
  label = Who
}
action { run:echo %{WHO} }
F
    while (@extra) { put( shift(@extra), shift(@extra) ) }
    return $dir;
}

my $work = tempdir( CLEANUP => 1 );
my $tree = menu_tree( "$work/ops-v1", 'Ops menu v1' );
put( "$tree/.git/config", "[core]\n" );
my $bindir = "$home/.local/bin";

# --- refusals leave nothing behind -----------------------------------------
my $before = snapshot();

SKIP: {
    skip 'running as root', 3 if $> == 0;
    my ( $o, $rc ) = build( 'install-instance', 'ops', '--from', $tree, '--system' );
    isnt( $rc, 0, '--system as a normal user is refused' );
    like( $o, qr/must be run by root/, '  with a message that says why' );
    is( snapshot(), $before, '  and nothing was written' );
}

my ( $o, $rc ) = build( 'install-instance', 'ops', '--from', $tree, '--restricted' );
isnt( $rc, 0, '--user --restricted is refused' );
like( $o, qr/--restricted needs --system/, '  restricted mode reads no per-user directory' );

# A tree that fails ccfe -k installs nothing.
my $bad = menu_tree( "$work/bad", 'Bad', "$work/bad/ops.menu", <<'M' );
title {
  Bad
}
item {
  id     = A
  descr  = No action here
}
M
( $o, $rc ) = build( 'install-instance', 'ops', '--from', $bad );
isnt( $rc, 0, 'a tree with an item that has no action is refused' );
like( $o, qr/no action/, '  the ccfe -k message is shown' );
like( $o, qr/nothing installed/, '  and the refusal says so' );
is( snapshot(), $before, '  and nothing was written' );

my $warn = menu_tree( "$work/warn", 'Warn', "$work/warn/ops.d/pick.form", <<'F' );
title {
  Quoted twice
}
field {
  id    = WHO
  len   = 10
  type  = STRING
  label = Who
}
action { run:echo '%{WHO}' }
F
( $o, $rc ) = build( 'install-instance', 'ops', '--from', $warn );
isnt( $rc, 0, 'a tree whose form draws a ccfe -k warning is refused (-W)' );
is( snapshot(), $before, '  and nothing was written' );

my $nostart = tempdir( DIR => $work );
put( "$nostart/other.menu", "title {\n  Other\n}\nitem {\n  id=A\n  descr=A\n  action=run:ls\n}\n" );
( $o, $rc ) = build( 'install-instance', 'ops', '--from', $nostart );
isnt( $rc, 0, 'a tree with no NAME.menu (and no ccfe.menu) is refused' );
is( snapshot(), $before, '  and nothing was written' );

my $linked = menu_tree( "$work/linked", 'Linked' );
symlink( '/etc/passwd', "$linked/leak" ) or die "symlink: $!";
( $o, $rc ) = build( 'install-instance', 'ops', '--from', $linked );
isnt( $rc, 0, 'a tree holding a symbolic link is refused' );
like( $o, qr/plain files and directories/, '  with the reason' );

for my $n ( '../x', 'a b', '.hidden', 'ccfe', '' ) {
    ( $o, $rc ) = build( 'install-instance', "'$n'", '--from', $tree );
    isnt( $rc, 0, "instance name \"$n\" is refused" );
}
( $o, $rc ) = build( 'install-instance', 'ops' );
isnt( $rc, 0, 'no --from is refused' );
( $o, $rc ) = build( 'install-instance', 'ops', '--from', "$work/missing" );
isnt( $rc, 0, 'a --from directory that is not there is refused' );
{
    local $ENV{CCFE_RESTRICTED} = 1;
    ( $o, $rc ) = build( 'install-instance', 'ops', '--from', $tree );
    isnt( $rc, 0, 'under restricted mode install-instance is refused' );
}
is( snapshot(), $before, 'all those refusals together wrote nothing' );

# --- the install --------------------------------------------------------------
( $o, $rc ) = build( 'install-instance', 'ops', '--from', $tree );
is( $rc, 0, 'user install: exit 0' ) or diag $o;
like( $o, qr/starts at: ops/, '  reports where the instance starts' );
my $objs = "$home/.local/share/ccfe/ops";
ok( -f "$objs/ops.menu",       '  the menu is copied' );
ok( -f "$objs/ops.d/pick.form", '  and its form directory' );
ok( !-e "$objs/.git",          '  a .git directory is left out' );
is( sprintf( '%04o', ( stat "$objs/ops.menu" )[2] & 07777 ), '0644', '  files are 0644' );
is( sprintf( '%04o', ( stat "$objs/ops.d" )[2] & 07777 ), '0755', '  directories are 0755' );
my $conf = "$home/.config/ccfe/ops.conf";
ok( -f $conf, '  ops.conf is written' );
open( my $cf, '<', $conf ) or die;
my $conftext = do { local $/ = undef; <$cf> };
close $cf;
like( $conftext, qr/^\s*restricted\s*=\s*no\s*$/m, '  and says restricted = no' );
ok( -l "$bindir/ops", '  the instance link exists' );
is( readlink("$bindir/ops"), $bin, '  and points at the ccfe program' );
ok( -f "$home/.config/ccfe/ops.instance", '  a manifest lists what was made' );

$o = `"$bindir/ops" -k ops 2>&1`;
is( $? >> 8, 0, 'the linked name checks its own menu' );
like( $o, qr/^OK: menu "ops" -- title "Ops menu v1", 2 item\(s\)/m, '  from the instance folder' );

# The link opens the tree's own menu.
my $p = CCFE::Test::Pty->spawn( 80, 24, "$bindir/ops" );
$p->pump(1.5);
my $scr = $p->screen;
like( $scr, qr/Ops menu v1/, 'running the instance opens ops.menu' );
like( $scr, qr/Disk free/,   '  with its items' );
$p->send("\e");
$p->pump(0.3);

# --- running it again replaces the folder ------------------------------------------
my $tree2 = menu_tree( "$work/ops-v2", 'Ops menu v2', "$work/ops-v2/extra.menu",
    "title {\n  Extra\n}\nitem {\n  id=A\n  descr=A\n  action=menu:ops\n}\n" );
my $stale = "$objs/stale.menu";
put( $stale, "left over from v1\n" );
( $o, $rc ) = build( 'install-instance', 'ops', '--from', $tree2 );
is( $rc, 0, 'a second run with a changed tree: exit 0' ) or diag $o;
ok( -f "$objs/extra.menu", '  the new object is there' );
ok( !-e $stale, '  an object of the old folder that is not in the new one is gone' );
$o = `"$bindir/ops" -k ops 2>&1`;
like( $o, qr/title "Ops menu v2"/, '  the instance shows the new menu' );
is( readlink("$bindir/ops"), $bin, '  the link is intact' );
my @stages = glob("$home/.local/share/ccfe/.stage.* $home/.local/share/ccfe/.old.*");
is( scalar(@stages), 0, '  no staging directory is left' );

# --- uninstall takes away exactly what was made ----------------------------------------
( $o, $rc ) = build( 'uninstall-instance', 'ops' );
is( $rc, 0, 'uninstall-instance: exit 0' ) or diag $o;
is( snapshot(), $before, '  the home is as it was before the first install' );

( $o, $rc ) = build( 'uninstall-instance', 'ops' );
isnt( $rc, 0, 'uninstalling what is not installed is an error' );

# With files of the user's own around, only ours go.
put( "$bindir/other",                 "#!/bin/sh\n" );
put( "$home/.config/ccfe/other.conf", "global {\n}\n" );
put( "$home/.local/share/ccfe/ccfe/mine.menu", "title {\n  Mine\n}\nitem {\n  id=A\n  descr=A\n  action=run:ls\n}\n" );
put( "$home/.local/share/ccfe/ops2/keep.menu", "mine\n" );
my $with_own = snapshot();
( $o, $rc ) = build( 'install-instance', 'ops', '--from', $tree );
is( $rc, 0, 'install beside the user\'s own files: exit 0' ) or diag $o;
isnt( snapshot(), $with_own, '  and it changed the home' );
( $o, $rc ) = build( 'uninstall-instance', 'ops' );
is( $rc, 0, 'uninstall: exit 0' ) or diag $o;
is( snapshot(), $with_own, '  the user\'s own files are untouched and everything else is gone' );

# Things that are not ours are not taken over.
put( "$bindir/ops", "#!/bin/sh\necho mine\n" );
( $o, $rc ) = build( 'install-instance', 'ops', '--from', $tree );
isnt( $rc, 0, 'a file already at the link path is not replaced' );
like( $o, qr/was not installed by install-instance/, '  and the message says why' );
open( my $kf, '<', "$bindir/ops" ) or die;
my $kept = <$kf>;
close $kf;
like( $kept, qr/^#!/, '  the file is as it was' );
unlink "$bindir/ops";
make_path("$home/.local/share/ccfe/ops");
put( "$home/.local/share/ccfe/ops/mine.menu", "mine\n" );
( $o, $rc ) = build( 'install-instance', 'ops', '--from', $tree );
isnt( $rc, 0, 'an objects folder of that name that is not ours is not replaced' );
ok( -f "$home/.local/share/ccfe/ops/mine.menu", '  its content is as it was' );
system( 'rm', '-rf', "$home/.local/share/ccfe/ops" );

# A manifest that points elsewhere removes nothing.
( $o, $rc ) = build( 'install-instance', 'ops', '--from', $tree );
is( $rc, 0, 'install again: exit 0' ) or diag $o;
{
    my $m = "$home/.config/ccfe/ops.instance";
    open( my $fh, '<', $m ) or die;
    my $t = do { local $/ = undef; <$fh> };
    close $fh;
    $t =~ s{^dir .*$}{dir $work}m;
    put( $m, $t );
}
( $o, $rc ) = build( 'uninstall-instance', 'ops' );
isnt( $rc, 0, 'a manifest listing a path that is not the instance\'s is refused' );
ok( -d $work, '  and that path is still there' );
ok( -f "$home/.local/share/ccfe/ops/ops.menu", '  and so is the instance' );
{
    my $m = "$home/.config/ccfe/ops.instance";
    open( my $fh, '<', $m ) or die;
    my $t = do { local $/ = undef; <$fh> };
    close $fh;
    $t =~ s{^dir .*$}{dir $objs}m;
    put( $m, $t );
}
( $o, $rc ) = build( 'uninstall-instance', 'ops' );
is( $rc, 0, 'with the manifest right again the uninstall works' ) or diag $o;
unlink "$bindir/other", "$home/.config/ccfe/other.conf";

# --- the trust rule the system install is checked with ---------------------------------
my $t = tempdir( CLEANUP => 1 );    # owned by the user who installed ccfe
chmod 0755, $t;
put( "$t/a/b.menu", "x\n" );
chmod 0755, "$t/a";    # a umask of 002 would make it group-writable
chmod 0644, "$t/a/b.menu";
( $o, $rc ) = build( 'check-trusted', "$t/a/b.menu" );
is( $rc, 0, 'check-trusted: a file under owner-only-writable directories is trusted' )
  or diag $o;
chmod 0775, "$t/a";
( $o, $rc ) = build( 'check-trusted', "$t/a/b.menu" );
is( $rc, 1, 'check-trusted: a group-writable parent is not' );
like( $o, qr/not trusted/, '  and it says so' );
chmod 0755, "$t/a";
chmod 0666, "$t/a/b.menu";
( $o, $rc ) = build( 'check-trusted', "$t/a/b.menu" );
is( $rc, 1, 'check-trusted: a world-writable file is not' );
chmod 0644, "$t/a/b.menu";
chmod 0777, "$t/a";
( $o, $rc ) = build( 'check-trusted', '-r', $t );
is( $rc, 1, 'check-trusted -r: a world-writable directory below the path is not' );
chmod 0755, "$t/a";
( $o, $rc ) = build( 'check-trusted', '-r', $t );
is( $rc, 0, 'check-trusted -r: the same tree made safe is trusted' ) or diag $o;
( $o, $rc ) = build('check-trusted');
isnt( $rc, 0, 'check-trusted with no path is an error' );

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );

done_testing;
