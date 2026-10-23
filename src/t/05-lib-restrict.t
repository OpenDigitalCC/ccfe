#!/usr/bin/perl
#
# Unit tests for CCFE::Restrict -- the pure security-policy module.
#
# These need no terminal and no ccfe.pl: the module is a functional core
# (every decision is a pure function of its arguments), which is the whole
# point of extracting it.  ccfe.pl's behavioural wiring is covered by
# t/04-restricted.t.
#
use strict;
use warnings;
use Test::More;
use FindBin qw($Bin);
use lib "$Bin/../lib";

use_ok('CCFE::Restrict') or BAIL_OUT('cannot load CCFE::Restrict');

# ---- denies_shell ------------------------------------------------------
ok( !CCFE::Restrict::denies_shell(0), 'shell allowed when not restricted' );
ok( CCFE::Restrict::denies_shell(1),  'shell denied when restricted' );

# ---- denies_verb -------------------------------------------------------
ok( !CCFE::Restrict::denies_verb( 0, [], 'system', 'vi' ),
    'system allowed when not restricted' );
ok( CCFE::Restrict::denies_verb( 1, [], 'system', 'vi' ),
    'system denied when restricted with empty allowlist' );
ok( CCFE::Restrict::denies_verb( 1, undef, 'exec', '/bin/sh' ),
    'exec denied when restricted (undef allowlist tolerated)' );
ok( !CCFE::Restrict::denies_verb( 1, [], 'run', 'df -h' ),
    'run is never gated' );
ok( !CCFE::Restrict::denies_verb( 1, [], 'menu', 'demo' ),
    'menu is never gated' );
ok( !CCFE::Restrict::denies_verb( 1, [ 'top', 'df' ], 'system', 'df -h' ),
    'allowlisted program permitted' );
ok( CCFE::Restrict::denies_verb( 1, ['top'], 'system', 'vi' ),
    'non-allowlisted program denied' );
ok(
    CCFE::Restrict::denies_verb( 1, ['df'], 'system', '/usr/bin/df -h' ),
    'a bare allowlist name does not match a typed full path'
);
ok(
    !CCFE::Restrict::denies_verb(
        1, ['/usr/bin/df'], 'system', '/usr/bin/df -h'
    ),
    'an absolute allowlist entry matches the same typed path exactly'
);
ok( CCFE::Restrict::denies_verb( 1, ['df'], 'system', '' ),
    'empty command denied under restriction' );

# ---- allowlist cannot be satisfied by a look-alike ------------------
use File::Temp qw(tempdir);
my $tmp = tempdir( CLEANUP => 1 );
for my $n (qw(less top)) {
    my $f = "$tmp/$n";
    open( my $fh, '>', $f ) or die $!;
    print {$fh} "#!/bin/sh\nexit 0\n";
    close $fh;
    chmod 0755, $f;
}
symlink '/bin/true', "$tmp/lnk-less";
my $sys = '/usr/bin:/bin';
for my $cmd ( './less', "$tmp/less", '../less', 'bin/less' ) {
    ok( CCFE::Restrict::denies_verb( 1, ['less'], 'system', $cmd, $sys ),
        "look-alike path '$cmd' refused when 'less' is allowed" );
}
ok( CCFE::Restrict::denies_verb( 1, ['less'], 'exec', "$tmp/lnk-less", $sys ),
    'a symlink named less in a user dir is refused' );
ok( CCFE::Restrict::denies_verb( 1, [ 'less' ], 'exec', "$tmp/less", $sys ),
    'user-dir program refused' );
ok( CCFE::Restrict::denies_verb( 1, ["$tmp/less"], 'exec', 'less', $sys ),
    'absolute entry does not match a bare word resolved elsewhere' );
ok( !CCFE::Restrict::denies_verb( 1, ["$tmp/less"], 'exec', "$tmp/less", $sys ),
    'absolute entry matches the identical absolute path' );

# The same, independent of what the host has installed: a bare word that is
# only the basename of an absolute entry, and is on no PATH dir, is refused
# (not "not found").
{
    my $ghost = "$tmp/ccfe-no-such-program-$$";
    open( my $gh, '>', $ghost ) or die $!;
    close $gh;
    chmod 0755, $ghost;
    my $r = CCFE::Restrict::resolve( [$ghost], 'ccfe-no-such-program-' . $$, $sys );
    is( $r->{why}, 'denied',
        'a bare word matching only an absolute entry, on no PATH dir, is denied' );
    $r = CCFE::Restrict::resolve( ['ccfe-no-such-program'], 'ccfe-no-such-program', $sys );
    is( $r->{why}, 'notfound', 'an allowlisted bare name that is not installed is "notfound"' );
}
my $r = CCFE::Restrict::resolve( ['true'], 'true --version', $sys );
is( $r->{why}, 'ok', 'bare name found in a system dir resolves' );
like( $r->{abs}, qr{^/(usr/)?bin/true$}, '  ... to an absolute path' );
is_deeply( $r->{argv}, [ 'true', '--version' ], '  ... argv[0] as typed' );
$r = CCFE::Restrict::resolve( ['less'], 'less x', "$tmp:/usr/bin" );
is( $r->{why}, 'denied',
    'bare name found first in a user-owned PATH dir is not trusted' );
$r = CCFE::Restrict::resolve( ['ccfe-no-such-prog'], 'ccfe-no-such-prog a ; b', $sys );
is( $r->{why}, 'notfound', 'allowlisted but absent is reported as not found' );
ok( !CCFE::Restrict::denies_verb( 1, ['ccfe-no-such-prog'], 'exec', 'ccfe-no-such-prog a', $sys ),
    '  ... and is left for the caller to report' );
$r = CCFE::Restrict::resolve( ['echo'], q{echo '\' ; echo SHELL-REACHED}, $sys );
is( $r->{why}, 'empty', 'input shellwords calls unbalanced gives empty argv' );
ok( CCFE::Restrict::denies_verb( 1, ['echo'], 'exec', q{echo '\' ; echo SHELL-REACHED}, $sys ),
    '  ... and is refused' );

# ---- safe_path -----------------------------------------------------------
is( CCFE::Restrict::safe_path( '/home/u/bin:/usr/bin:.::rel:/home/u:/home/u/x:/bin:/usr/bin', '/home/u' ),
    '/usr/bin:/bin', 'safe_path drops HOME entries, relative, empty and duplicates' );
is( CCFE::Restrict::safe_path( '/home/ubuntu/bin:/usr/bin', '/home/u' ),
    '/home/ubuntu/bin:/usr/bin', 'safe_path does not match HOME as a string prefix' );

# ---- harden_env --------------------------------------------------------
my %env = (
    LD_PRELOAD      => '/tmp/evil.so',
    LD_LIBRARY_PATH => '/tmp',
    BASH_ENV        => '/tmp/x',
    ENV             => '/tmp/x',
    CDPATH          => '/tmp',
    PATH            => '/usr/bin',
);
CCFE::Restrict::harden_env( \%env );
ok( !exists $env{LD_PRELOAD},      'LD_PRELOAD stripped' );
ok( !exists $env{LD_LIBRARY_PATH}, 'LD_LIBRARY_PATH stripped' );
ok( !exists $env{BASH_ENV},        'BASH_ENV stripped' );
ok( !exists $env{ENV},             'ENV stripped' );
ok( !exists $env{CDPATH},          'CDPATH stripped' );
is( $env{IFS},  " \t\n",   'IFS reset to a safe value' );
is( $env{PATH}, '/usr/bin', 'unrelated variables left intact' );
ok( !exists $env{LESSSECURE}, 'LESSSECURE not forced when unrestricted' );
ok( !exists $env{SHELL},      'SHELL not forced when unrestricted' );

my %renv = ( SHELL => '/bin/bash', EDITOR => 'vi', VISUAL => 'vi', PAGER => 'less' );
CCFE::Restrict::harden_env( \%renv, 1 );
is( $renv{LESSSECURE}, 1, 'restricted: LESSSECURE=1' );
is( $renv{SHELL},  '/bin/false', 'restricted: SHELL pinned' );
is( $renv{EDITOR}, '/bin/false', 'restricted: EDITOR pinned' );
is( $renv{VISUAL}, '/bin/false', 'restricted: VISUAL pinned' );
is( $renv{PAGER},  'cat',        'restricted: PAGER pinned' );

# ---- sh_quote ----------------------------------------------------------
is( CCFE::Restrict::sh_quote('plain'), "'plain'", 'plain value quoted' );
is( CCFE::Restrict::sh_quote(q{a'b}), q{'a'\''b'},
    'embedded single quote escaped' );
is( CCFE::Restrict::sh_quote('; rm -rf ~'), q{'; rm -rf ~'},
    'metacharacters neutralised into one literal word' );
is( CCFE::Restrict::sh_quote(undef), q{''}, 'undef becomes empty quoted word' );

done_testing();
