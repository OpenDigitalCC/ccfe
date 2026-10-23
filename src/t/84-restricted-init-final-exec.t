#!/usr/bin/perl
#
# Restricted mode and the commands a form runs while it loads, and the last
# check before exec:.
#
#  - a form's init{} and a field's `default = command:` run as argv, resolved
#    against the allowlist, never through a shell: one that needs a shell
#    (`;`, a pipe) is refused and runs nothing, an allowlisted plain one runs;
#  - the resolve at the very end of an exec: (after the menu has gone) refuses
#    a program that passed the first check and has disappeared since: exit
#    status 127, nothing run. The test reaches it with a fake `clear` (ccfe
#    runs `clear` between the two checks) that removes the program.
#
# Set-up follows t/57: the installed tree stands in for a root-owned one and is
# made read-only, because restricted mode reads only trusted configuration and
# objects.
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
plan skip_all => 'running as root (trust checks are meaningless)' if $> == 0;

my $prefix = tempdir( CLEANUP => 1 );
my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install failed: $log" unless $? == 0 && -x "$prefix/bin/ccfe";

END {
    system( 'chmod', '-R', 'u+w', $prefix ) if defined $prefix;
}

my $objs = "$prefix/share/ccfe/objects/ccfe";
my $work = tempdir( CLEANUP => 1 );    # markers, the extra bin dir, fake clear
my $xbin = "$work/xbin";
my $fake = "$work/fakebin";
make_path( $xbin, $fake );

sub put {
    my ( $file, $text, $mode ) = @_;
    open( my $fh, '>', $file ) or die "write $file: $!";
    print {$fh} $text;
    close($fh);
    chmod $mode, $file if defined $mode;
    return;
}

open( my $cf, '>>', "$prefix/etc/ccfe.conf" ) or die $!;
print {$cf} <<"CONF";

global {
  restricted = yes
  restricted_allow = echo
  restricted_allow = $xbin/ccfe-vanishing
  path = $xbin
}
CONF
close($cf);

sub form {
    my ( $name, $pre, $field_extra ) = @_;
    $pre //= ''; $field_extra //= '';
    put( "$objs/$name.form", <<"FORM" );
title { $name }
$pre
field {
  id    = INITV
  len   = 30
  type  = STRING
  label = Value
$field_extra
}
action { run:echo done }
FORM
    return;
}

form( 'initbad', "init { command:echo INITV=SHELLRAN; touch $work/M-init }" );
form( 'initok',  "init { command:echo INITV=from-init-ok }" );
form( 'defbad',  '', "  default = command:echo SHELLRAN; touch $work/M-def" );
form( 'defok',   '', "  default = command:echo from-default-ok" );

put( "$objs/finalexec.menu", <<'MENU' );
title { Final exec }
item {
  id     = X
  descr  = exec a program that vanishes
  action = exec:ccfe-vanishing
}
MENU

# The allowlisted program, and the `clear` that removes it.
put( "$xbin/ccfe-vanishing", "#!/bin/sh\ntouch $work/M-ran\n", 0755 );
put( "$fake/clear", "#!/bin/sh\nrm -f $xbin/ccfe-vanishing\n", 0755 );

system( 'chmod', '-R', 'a-w', "$prefix/etc", "$prefix/share/ccfe/objects" );

plan tests => 12;

sub drive {
    my ( $name, $pump ) = @_;
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", $name );
    $p->pump( $pump // 1.5 );
    my $scr = $p->screen;
    $p->send("\r");    # dismiss any pop-up
    $p->pump(0.4);
    $p->send("\e");
    $p->pump(0.3);
    $p->send("\e");
    $p->pump(0.3);
    return $scr;
}

my $refused = qr/not permitted here/;

# ---- init{} ---------------------------------------------------------------
my $scr = drive('initbad');
ok( !-e "$work/M-init", 'init with `;` under -R: no shell ran (marker absent)' );
like( $scr, $refused, '  and the restricted message is shown' );
unlike( $scr, qr/SHELLRAN/, '  and nothing was taken from it' );

$scr = drive('initok');
like( $scr, qr/from-init-ok/, 'an allowlisted plain init runs and fills the field' );

# ---- default = command: ---------------------------------------------------
$scr = drive('defbad');
ok( !-e "$work/M-def", 'default command with `;` under -R: no shell ran (marker absent)' );
unlike( $scr, qr/SHELLRAN/, '  and the field does not hold its output' );

$scr = drive('defok');
like( $scr, qr/from-default-ok/, 'an allowlisted plain default command runs' );

# ---- the final restricted resolve before exec: ----------------------------
{
    local $ENV{PATH} = "$fake:$ENV{PATH}";
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'finalexec' );
    $p->pump(1.3);
    $p->send("\r");
    $p->pump(1.5);
    my ( $exit, $sig ) = $p->wait(3);
    ok( !-e "$xbin/ccfe-vanishing", 'the program was removed between the two checks' );
    is( $exit, 127, '  and the final check ended ccfe with status 127' );
    ok( !-e "$work/M-ran", '  without running anything' );
    like( $p->screen, qr/not found.*"ccfe-vanishing"|"ccfe-vanishing".*not found/i,
        '  and says which program was missing' );
}

system( 'chmod', '-R', 'u+w', "$prefix/etc", "$prefix/share/ccfe/objects" );
CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
