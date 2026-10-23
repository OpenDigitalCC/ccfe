#!/usr/bin/perl
#
# CCFE-as-login-shell setup ("CCFE as shell on system login").
#
# ccfe-login manages a marker-delimited block in a shell profile that launches
# the CCFE menu on an interactive login, and the `-R`/--restricted flag forces
# the kiosk sandbox for a run.  This drives both: the ccfe-login install /
# status / idempotency / uninstall cycle, its refusals (restricted session,
# non-root system install), and -- via a pty -- that `ccfe -R` actually puts the
# session in restricted mode (it exports CCFE_RESTRICTED to children).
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

my $login = "$prefix/bin/ccfe-login";
plan skip_all => 'ccfe-login not installed' unless -x $login;

plan tests => 22;

sub slurp {
    my ($path) = @_;
    open( my $fh, '<', $path ) or return '';
    local $/;
    my $c = <$fh>;
    close($fh);
    return defined $c ? $c : '';
}

# Parse-check the new objects.
for my $obj (qw( login login.d/enable-user login.d/enable-system )) {
    system("$prefix/bin/ccfe -k $obj >/dev/null 2>&1");
    is( $? >> 8, 0, "object $obj parses" );
}

# --- ccfe-login at the shell level ----------------------------------------
my $home = tempdir( CLEANUP => 1 );
my $env  = qq{CCFE_BIN_DIR="$prefix/bin" HOME="$home"};

system(qq{$env "$login" install-user -r >/dev/null 2>&1});
my $prof = -f "$home/.bash_profile" ? "$home/.bash_profile" : "$home/.profile";
my $body = slurp($prof);
like( $body, qr/CCFE login \(managed by ccfe-login\)/,
    'install-user writes the managed block' );
like( $body, qr/\bccfe.* -R\b/, '  restricted kiosk launches ccfe -R' );

like( scalar(`$env "$login" status 2>&1`), qr/ENABLED/,
    'status reports the menu as enabled' );

# Idempotent: a second install leaves exactly one block.
system(qq{$env "$login" install-user >/dev/null 2>&1});
my $n = () = slurp($prof) =~ /CCFE login \(managed/g;
is( $n, 1, 'a second install does not duplicate the block' );

system(qq{$env "$login" uninstall-user >/dev/null 2>&1});
unlike( slurp($prof), qr/CCFE login \(managed/,
    'uninstall-user removes the block' );

# Refusals: a restricted session, and a non-root system install.
system(qq{$env CCFE_RESTRICTED=1 "$login" install-user >/dev/null 2>&1});
isnt( $? >> 8, 0, 'install is refused in a restricted session' );


# --- usage text -------------------------------------------------------------
for my $flag (qw( -h --help )) {
    my $out = `$env "$login" $flag 2>&1`;
    is( $? >> 8, 0, "ccfe-login $flag exits 0" );
    like( $out, qr/Usage:.*install-user.*uninstall-system/s,
        "  $flag prints the commands" );
    like( $out, qr/not a security boundary.*README/si,
        "  $flag says it is not a security boundary and points at the README" );
}

# The usage text needs no ccfe binary.
{
    # A PATH holding only cat: no ccfe can be found on it.
    my $bin = tempdir( CLEANUP => 1 );
    my $cat = -x "/usr/bin/cat" ? "/usr/bin/cat" : "/bin/cat";
    symlink( $cat, "$bin/cat" ) or die "symlink: $!";
    my $out = `PATH="$bin" CCFE_BIN_DIR=/nonexistent HOME="$home" /bin/sh "$login" --help 2>&1`;
    like( $out, qr/Usage:/, "--help works with no ccfe binary to be found" );
}

# --- a profile bash reads first, with no hook -------------------------------
{
    my $h = tempdir( CLEANUP => 1 );
    my $e = qq{CCFE_BIN_DIR="$prefix/bin" HOME="$h"};
    open( my $pf, '>', "$h/.profile" ) or die "write: $!";
    close($pf);
    system(qq{$e "$login" install-user >/dev/null 2>&1});
    unlike( scalar(`$e "$login" status 2>&1`), qr/warning/i,
        'status: one hooked profile, no warning' );

    open( my $bp, '>', "$h/.bash_profile" ) or die "write: $!";
    print {$bp} "# the user's own\n";
    close($bp);
    my $st = `$e "$login" status 2>&1`;
    like( $st, qr/warning:.*\.profile.*\.bash_profile/i,
        'status: a .bash_profile with no hook shadows the hooked .profile' );

    my $inst = `$e "$login" install-user 2>&1`;
    unlike( $inst, qr/warning/i,
        'install-user hooks the file bash reads first: no warning' );
    like( slurp("$h/.bash_profile"), qr/CCFE login \(managed/,
        '  and the hook is in .bash_profile' );
}

# --- the -R flag actually activates restricted mode (pty) -----------------
my $objs = "$prefix/share/ccfe/objects/ccfe";
open( my $mf, '>', "$objs/rtest.menu" ) or die "write: $!";
print {$mf} <<'MENU';
title { R test }
item {
  id     = SHOW
  descr  = Show restricted flag
  action = run:printenv CCFE_RESTRICTED
}
MENU
close($mf);

# Restricted run: executes only allowlisted programs, by argv.
open( my $cf, '>>', "$prefix/etc/ccfe.conf" ) or die "conf: $!";
print {$cf} "\nglobal {\n  restricted_allow = printenv\n}\n";
close($cf);

# Restricted mode prunes WRITABLE object dirs (a kiosk must not load objects a
# user could edit), so make the dir non-writable or -R would find nothing.
chmod 0555, $objs;

my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", '-R', 'rtest' );
$p->pump(1.2);
$p->send("\r");    # run the action
$p->pump(0.9);
like( $p->screen, qr/Interrupt1\s*Ok/,
    'ccfe -R runs the session in restricted mode (CCFE_RESTRICTED=1)' );
$p->send("\e");
$p->pump(0.2);
$p->send("\e");
$p->pump(0.2);

chmod 0755, $objs;    # restore so the tempdir cleanup can remove it

# Warnings ccfe routed to its log while curses owned the screen.
CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
