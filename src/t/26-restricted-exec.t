#!/usr/bin/perl
#
# RESTRICTED shell-free execution (TD-1c).
#
# Under `restricted = yes`, system:/exec: are run via argv (system { $prog }
# @argv), not /bin/sh -c, so the allowlisted program name is what actually
# runs: shell chaining (`;`/`&&`/`$()`/backticks) and %{field} metacharacters
# can no longer reach a shell. This drives an allowlisted `echo` whose argument
# string contains `; touch <marker>` and asserts the chained touch never runs
# (the marker file is not created) while echo itself does.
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
plan skip_all => 'Curses not installed'     unless eval { require Curses; 1 };
plan skip_all => 'no installer' unless -f "$src/install.sh";

my $prefix = tempdir( CLEANUP => 1 );
my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install failed: $log" unless $? == 0 && -x "$prefix/bin/ccfe";

# System config: restricted, allowing only `echo`.
open( my $cf, '>', "$prefix/etc/ccfe.conf" ) or plan skip_all => "conf: $!";
print {$cf} "global {\n  restricted = yes\n  restricted_allow = echo\n  restricted_allow = printenv\n  restricted_allow = ccfe-nosuch-prog\n}\n";
close($cf);

# A menu whose item chains a touch onto an allowlisted echo.
my $marker = "$prefix/PWNED";
my $objs   = "$prefix/share/ccfe/objects/ccfe";
open( my $mf, '>', "$objs/rtest.menu" ) or plan skip_all => "menu: $!";
print {$mf} <<"MENU";
title { Restricted exec test }
item {
  id     = T
  descr  = run it
  action = system(wait_key): echo SYSMARKER; touch $marker
}
MENU
close($mf);

# TD-1b refuses user-writable object dirs under RESTRICTED, so a real kiosk
# keeps its objects system-owned and read-only.  Mirror that here: drop the
# owner-write bit so the dir is not -w and stays on the search path.
# Extra single-item menus: each drives one hostile action.  A marker file or
# the string SHELL-REACHED showing up proves a shell was reached.
my %case = (
    # exec: input that Text::ParseWords reads as unbalanced (0 argv words)
    unbal => "exec:echo '\\' ; touch $prefix/M-unbal ; echo SHELL-REACHED",
    # allowlisted program that is not installed: used to fall to the shell
    miss  => "exec:ccfe-nosuch-prog x ; touch $prefix/M-miss ; echo SHELL-REACHED",
    # same for system:
    sunbal => "system(wait_key): echo '\\' ; touch $prefix/M-sunbal ; echo SHELL-REACHED",
    # look-alike / full paths when the allowlist names a bare 'echo'
    rel  => "system(wait_key): ./echo SHELL-REACHED",
    abs  => "system(wait_key): /bin/echo SHELL-REACHED",
    # child environment
    lsec => "system(wait_key): printenv LESSSECURE",
    path => "system(wait_key): printenv PATH",
);
for my $name ( sort keys %case ) {
    open( my $m, '>', "$objs/c$name.menu" ) or plan skip_all => "menu: $!";
    print {$m} "title { Case $name }\nitem {\n  id = T\n  descr = hostile $name\n"
      . "  action = $case{$name}\n}\n";
    close($m);
}

chmod 0555, $objs;

plan tests => 4 + 11;

my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'rtest' );
$pty->pump(1.2);
like( $pty->screen, qr/run it/, 'the restricted menu opens' );

$pty->send("\r");    # activate the item -> system: action (wait_key)
$pty->pump(1.2);
like( $pty->screen, qr/SYSMARKER/,
    'the allowlisted echo runs (its argument string is printed verbatim)' );

ok( !-e $marker,
    'the chained `; touch` did NOT execute -- no shell (shell-free exec)' );

$pty->send(" ");     # dismiss the wait-for-key
$pty->pump(0.3);
$pty->send("\e");    # leave the menu

sub run_case {
    my ($name) = @_;
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", "c$name" );
    $p->pump(1.2);
    $p->send("\r");
    $p->pump(1.2);
    my $scr = $p->screen;
    $p->send("\r");    # dismiss any pop-up / wait-for-key
    $p->pump(0.3);
    $p->send(" ");
    $p->pump(0.3);
    $p->send("\e");
    $p->pump(0.3);
    return $scr;
}

for my $c (qw(unbal miss sunbal)) {
    my $scr = run_case($c);
    ok( !-e "$prefix/M-$c", "$c: the chained touch never ran (no shell)" );
    unlike( $scr, qr/SHELL-REACHED/, "$c: the shell echo never ran" );
}
for my $c (qw(rel abs)) {
    my $scr = run_case($c);
    unlike( $scr, qr/SHELL-REACHED/,
        "$c: a path form of a bare allowlist name is refused" );
}
like( run_case('lsec'), qr{Op:1/11\s*Press any key}, 'LESSSECURE=1 reaches restricted children' );
{
    my $scr = run_case('path');
    like( $scr, qr{/usr/bin}, 'restricted child PATH shows the system dirs' );
    unlike( $scr, qr{\Q$ENV{HOME}\E}, 'restricted child PATH has no HOME entry' );
}

chmod 0755, $objs;    # restore so File::Temp can clean the tempdir up

# Warnings ccfe routed to its log while curses owned the screen.
CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
