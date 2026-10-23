#!/usr/bin/perl
#
# Unit tests for the restricted-mode trust predicate in CCFE::Restrict:
# a path is trusted only if it and every parent are owned by a trusted uid and
# not group/world writable.  The trusted set is a parameter, so the test's own
# uid stands in for root.  No terminal and no ccfe.pl needed.
#
use strict;
use warnings;
use Test::More;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use File::Temp qw(tempdir);
use File::Path qw(make_path);

use_ok('CCFE::Restrict') or BAIL_OUT('cannot load CCFE::Restrict');

my $me   = $>;
my $mine = CCFE::Restrict::trusted_uids($me);
my $root = CCFE::Restrict::trusted_uids();

is_deeply( $root, [0], 'trusted set is root alone by default' );
is_deeply( CCFE::Restrict::trusted_uids( 5, 5, 0 ), [ 0, 5 ],
    'trusted set adds the extra uids once' );

my $t = tempdir( CLEANUP => 1 );
chmod 0755, $t;
make_path("$t/etc");
chmod 0755, "$t/etc";
my $f = "$t/etc/ccfe.conf";
open( my $fh, '>', $f ) or die;
print {$fh} "x\n";
close $fh;
chmod 0644, $f;

ok( CCFE::Restrict::path_trusted( $f, $mine ),
    'owned by a trusted uid, nothing writable by others: trusted' );
SKIP: {
    skip 'running as root', 1 if $> == 0;
    ok( !CCFE::Restrict::path_trusted( $f, $root ),
        'owned by a user outside the trusted set: not trusted' );
}

# The owner can make a file read-only, which must not make it trusted.
# (The trusted set here is "somebody else": uid +1 stands for the root account.)
chmod 0444, $f;
ok( !CCFE::Restrict::path_trusted( $f, [ $me + 1 ] ),
    'chmod a-w by the owner does not make an untrusted file trusted' );

chmod 0664, $f;
ok( !CCFE::Restrict::path_trusted( $f, $mine ),
    'group-writable file: not trusted even when owned by a trusted uid' );
chmod 0646, $f;
ok( !CCFE::Restrict::path_trusted( $f, $mine ),
    'world-writable file: not trusted' );
chmod 0644, $f;

chmod 0775, "$t/etc";
ok( !CCFE::Restrict::path_trusted( $f, $mine ),
    'group-writable parent directory: not trusted' );
chmod 0757, "$t/etc";
ok( !CCFE::Restrict::path_trusted( $f, $mine ),
    'world-writable parent directory: not trusted' );
chmod 01777, "$t/etc";
ok( CCFE::Restrict::path_trusted( $f, $mine ),
    'sticky trusted-owned parent (like /tmp) is accepted' );
chmod 0755, "$t/etc";

chmod 0777, $t;
ok( !CCFE::Restrict::path_trusted( $f, $mine ),
    'world-writable grandparent: not trusted' );
chmod 0755, $t;

# A directory is judged by the same rule, and its own write bits matter.
ok( CCFE::Restrict::path_trusted( "$t/etc", $mine ), 'trusted directory' );
chmod 01777, "$t/etc";
ok( !CCFE::Restrict::path_trusted( "$t/etc", $mine ),
    'a sticky world-writable target directory is still not trusted' );
chmod 0755, "$t/etc";

# Symlinks are resolved, so a link cannot launder an untrusted directory.
make_path("$t/evil");
chmod 0777, "$t/evil";
open( my $ef, '>', "$t/evil/ccfe.conf" ) or die;
close $ef;
symlink( "$t/evil/ccfe.conf", "$t/etc/link.conf" ) or die;
ok( !CCFE::Restrict::path_trusted( "$t/etc/link.conf", $mine ),
    'a symlink into a writable directory is not trusted' );

ok( !CCFE::Restrict::path_trusted( "$t/etc/missing.conf", $mine ),
    'a path that does not exist is not trusted' );
ok( !CCFE::Restrict::path_trusted( undef, $mine ), 'undef path: not trusted' );
ok( !CCFE::Restrict::path_trusted( '', $mine ),    'empty path: not trusted' );

# in_user_dirs / restricted_path_ok
ok( CCFE::Restrict::in_user_dirs( "$t/etc/ccfe.conf", "$t/etc" ),
    'a file inside a per-user directory is recognised' );
ok( !CCFE::Restrict::in_user_dirs( "$t/etc2/ccfe.conf", "$t/etc" ),
    'a sibling that shares the name prefix is not inside' );
ok( !CCFE::Restrict::in_user_dirs( $f, undef, '' ), 'empty dir list entries ignored' );
ok( !CCFE::Restrict::restricted_path_ok( $f, $mine, ["$t/etc"] ),
    'a trusted file under a per-user directory is skipped outright' );
ok( CCFE::Restrict::restricted_path_ok( $f, $mine, ["$t/other"] ),
    'a trusted file outside the per-user directories is accepted' );

# Environment directory overrides
my %env = (
    CCFE_ETC_DIR => '/x',
    CCFE_MSG_DIR => '/y',
    CCFE_OBJ_DIR => '',
    PATH         => '/usr/bin',
);
is_deeply( [ CCFE::Restrict::dir_env_overrides( \%env ) ],
    [ 'CCFE_ETC_DIR', 'CCFE_MSG_DIR' ],
    'only set, non-empty overrides are reported' );
my @was = CCFE::Restrict::scrub_dir_env( \%env );
is( scalar @was, 2, 'scrub reports what was set' );
ok( !exists $env{CCFE_ETC_DIR} && !exists $env{CCFE_MSG_DIR}
      && !exists $env{CCFE_OBJ_DIR},
    'scrub removes every directory override' );
is( $env{PATH}, '/usr/bin', 'scrub leaves other variables alone' );
my %want = map { $_ => 1 } CCFE::Restrict::dir_env_vars();
ok( $want{$_}, "dir_env_vars lists $_" )
  for qw(CCFE_PREFIX CCFE_ETC_DIR CCFE_BIN_DIR CCFE_LOG_DIR CCFE_MSG_DIR
  CCFE_OBJ_DIR CCFE_THEME_DIR CCFE_KEYMAP_DIR);

done_testing;
