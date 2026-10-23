#!/usr/bin/perl
#
# The log: private, in the user's XDG state directory, never following a planted
# link, loud when it cannot be written, and silent about hidden-field values.
#
# Each scenario runs ccfe on a pty with its own HOME / XDG tree.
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

my $prefix = tempdir( CLEANUP => 1 );
my $ilog   = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install failed: $ilog"
  unless $? == 0 && -x "$prefix/bin/ccfe";

my $objs = "$prefix/share/ccfe/objects/ccfe";
open( my $fh, '>', "$objs/logtest.form" ) or plan skip_all => "write: $!";
print {$fh} <<'FORM';
title { Log test }
field {
  id    = USER
  len   = 20
  type  = STRING
  label = User
}
field {
  id     = PW
  len    = 20
  type   = STRING
  hidden = YES
  label  = Password
}
action { run(log):echo GOT-%{USER}-%{PW} }
FORM
close($fh);

plan tests => 18;

# A fresh per-user tree; returns the XDG state dir.
sub fresh_home {
    my $h = tempdir( CLEANUP => 1 );
    @ENV{qw(HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME XDG_STATE_HOME)} =
      ( $h, "$h/.config", "$h/.local/share", "$h/.cache", "$h/.local/state" );
    return "$h/.local/state";
}

sub slurp {
    my ($f) = @_;
    open( my $in, '<', $f ) or return '';
    local $/;
    my $t = <$in>;
    close($in);
    return $t;
}

sub leave {
    my ($pty) = @_;
    for ( 1 .. 3 ) { $pty->send("\e"); $pty->pump(0.3); }
    $pty->wait(3);
    return;
}

# ---- default location, mode, and masking of the hidden field ------------
{
    my $state = fresh_home();
    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'logtest' );
    $pty->pump(1.3);
    $pty->send("alice");
    $pty->pump(0.4);
    $pty->send("\eOB");
    $pty->pump(0.4);
    $pty->send("s3cr3tpw");
    $pty->pump(0.4);
    $pty->send("\r");
    $pty->pump(1.5);
    like( $pty->screen, qr/GOT-alice-s3cr3tpw/,
        'the form ran with the hidden value substituted' );
    leave($pty);

    my $logf = "$state/ccfe/ccfe.log";
    ok( -f $logf, 'the log is in the XDG state directory' );
    is( sprintf( '%04o', ( stat $logf )[2] & 07777 ), '0600',
        '  mode 0600' );
    is( sprintf( '%04o', ( stat "$state/ccfe" )[2] & 07777 ), '0700',
        '  in a 0700 directory' );
    my $text = slurp($logf);
    like( $text, qr/GOT-'alice'-'\*\*\*\*'/, 'the hidden value is logged as ****' );
    unlike( $text, qr/s3cr3tpw/, '  and the real value appears nowhere in the log' );
    ok( !-e "$prefix/log", 'the installer made no shared log directory' );
    CCFE::Test::LogGate->no_warnings( $logf, 'no Perl warnings in the log' );
}

# ---- a link planted at the log path is not followed ---------------------
{
    my $state  = fresh_home();
    my $victim = "$state/victim.txt";
    make_path("$state/ccfe");
    open( my $v, '>', $victim ) or die $!;
    print {$v} "untouched\n";
    close($v);
    symlink( $victim, "$state/ccfe/ccfe.log" ) or die $!;

    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'logtest' );
    $pty->pump(1.3);
    like( $pty->screen, qr/LOG WRITE ERROR/,
        'a link at the log path gives a visible notice' );
    leave($pty);
    is( slurp($victim), "untouched\n", '  and the link target is not written' );
}

# ---- an unwritable configured log path is reported ----------------------
{
    my $state = fresh_home();
    my $blocker = "$ENV{HOME}/blocker";
    open( my $b, '>', $blocker ) or die $!;
    close($b);
    my $conf = "$prefix/etc/ccfe.conf";
    my $was  = slurp($conf);
    open( my $cf, '>>', $conf ) or die $!;
    print {$cf} "\nglobal {\n  log_fname = $blocker/sub/x.log\n}\n";
    close($cf);

    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'logtest' );
    $pty->pump(1.3);
    like( $pty->screen, qr/LOG WRITE ERROR/,
        'an unwritable configured log path gives a visible notice' );
    like( $pty->screen, qr/cannot open the log/, '  saying what failed' );
    leave($pty);

    # A writable configured path wins over the default.
    my $custom = "$ENV{HOME}/custom.log";
    open( $cf, '>', $conf ) or die $!;
    print {$cf} $was, "\nglobal {\n  log_fname = $custom\n}\n";
    close($cf);
    $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'logtest' );
    $pty->pump(1.3);
    $pty->send("bob");
    $pty->pump(0.4);
    $pty->send("\r");
    $pty->pump(1.5);
    leave($pty);
    like( slurp($custom), qr/GOT-'bob'/, 'a configured log path is used' );
    ok( !-e "$state/ccfe/ccfe.log", '  and the default is not created' );

    open( $cf, '>', $conf ) or die $!;
    print {$cf} $was;
    close($cf);
}

# ---- debugging is off by default under restricted mode ------------------
{
    my $state = fresh_home();
    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", '-R', '-d',
        'logtest' );
    $pty->pump(1.5);
    leave($pty);
    my $refused = slurp("$state/ccfe/ccfe.log");
    like( $refused, qr/debugging disabled by configuration/,
        '-d is refused under -R unless the configuration permits it' );
    unlike( $refused, qr/Starting ccfe called as|Changed CWD to/,
        '  and no debug trace was written before the refusal' );

    $state = fresh_home();
    $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", '-d', 'logtest' );
    $pty->pump(1.5);
    leave($pty);
    my $allowed = slurp("$state/ccfe/ccfe.log");
    unlike( $allowed, qr/debugging disabled/, '-d is allowed without -R' );
    like( $allowed, qr/Starting ccfe called as/,
        '  and writes its start-up trace' );
}
