#!/usr/bin/perl
#
# The restart for a config-restricted instance happens only when the caller
# really set a CCFE_*_DIR override.
#
# ccfe exports CCFE_OBJ_DIR and CCFE_BIN_DIR for its children; that must not
# count as an override from the caller, or every config-restricted instance
# would restart as `ccfe -R` (a second start-up on every run).  The debug log
# names the restart.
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

my $prefix = tempdir( CLEANUP => 1 );
my $ilog   = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install failed: $ilog" unless $? == 0 && -x "$prefix/bin/ccfe";

sub put {
    my ( $file, $text, $mode ) = @_;
    open( my $fh, '>', $file ) or die "write $file: $!";
    print {$fh} $text;
    close $fh;
    chmod $mode, $file if defined $mode;
    return;
}

my $home = tempdir( CLEANUP => 1 );
local $ENV{HOME} = $home;
delete $ENV{XDG_CONFIG_HOME};
delete $ENV{XDG_DATA_HOME};
for my $v (qw(CCFE_PREFIX CCFE_ETC_DIR CCFE_BIN_DIR CCFE_LOG_DIR CCFE_MSG_DIR
  CCFE_OBJ_DIR CCFE_THEME_DIR CCFE_KEYMAP_DIR)) {
    delete $ENV{$v};
}

# Restricted by the system configuration, not by -R; debug allowed for the log.
open( my $cf, '>>', "$prefix/etc/ccfe.conf" ) or die "ccfe.conf: $!";
print {$cf} "\nglobal {\n  restricted = yes\n  permit_debug = yes\n}\n";
close $cf;
system( 'chmod', '-R', 'a-w', "$prefix/etc", "$prefix/share/ccfe/objects" );
END { system( 'chmod', '-R', 'u+w', $prefix ) if defined $prefix; }

sub run_log {
    my (%env) = @_;
    my $logf = CCFE::Test::LogGate->log_file($prefix);
    unlink $logf;
    local @ENV{ keys %env } = values %env if %env;
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", '-d', 'demo' );
    $p->pump(1.6);
    my $scr = $p->screen;
    $p->send("\e");
    $p->pump(0.3);
    my $t = '';
    if ( open( my $fh, '<', $logf ) ) { local $/ = undef; $t = <$fh>; close $fh }
    return ( $scr, $t );
}

my $RESTART = qr/directory overrides in the environment; restarting/;

my ( $scr, $lg ) = run_log();
like( $lg, qr/RESTRICTED/, 'control: the instance is restricted by configuration' );
unlike( $lg, $RESTART, 'no caller override: ccfe does not restart' );
my @starts = $lg =~ /Starting ccfe/g;
is( scalar(@starts), 1, '  and started once' );

my $evil = tempdir( CLEANUP => 1 );
make_path("$evil/obj/ccfe");
( $scr, $lg ) = run_log( CCFE_OBJ_DIR => "$evil/obj" );
like( $lg, $RESTART, 'caller CCFE_OBJ_DIR: ccfe restarts restricted' );
unlike( $lg, qr/load \Q$evil\E/, '  and never reads the override' );
like( $scr, qr/demo/, '  and the session still starts' );

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
done_testing;
