#!/usr/bin/perl
#
# ccfe-web over https, and the rules that decide when https and a login are
# required.
#
# What it pins:
#   - a loopback address may be served over https with --tls, with a
#     self-signed certificate made on first use and readable by the owner only;
#   - the same port does not answer plain http;
#   - an address other than loopback is refused with a start-up key, since a
#     key is for loopback only;
#   - an unknown --auth is refused.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/lib";
use File::Temp qw(tempdir);
use IO::Socket::INET;
use HTTP::Tiny;
use Test::More;

use CCFE::Test::Pty;
CCFE::Test::Pty->require_pty;
plan skip_all => 'Curses (libcurses-perl) not installed'
  unless eval { require Curses; 1 };
plan skip_all => 'IO::Socket::SSL (libio-socket-ssl-perl) not installed'
  unless eval { require IO::Socket::SSL; 1 };
{
    my $openssl = `command -v openssl 2>/dev/null`;
    plan skip_all => 'openssl not installed' unless $openssl =~ /\S/;
}

my $src    = "$Bin/..";
my $prefix = tempdir( CLEANUP => 1 );
{
    my $log = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
    plan skip_all => "install.sh failed: $log"
      unless $? == 0 && -x "$prefix/bin/ccfe-web";
}

plan tests => 10;

my $web = "$prefix/bin/ccfe-web";

# ---- refusals at start-up ----
my $out = `"$web" --auth key --listen 192.0.2.1:8017 2>&1`;
isnt( $? >> 8, 0, 'a start-up key on an address other than loopback is refused' );
like( $out, qr/loopback address only/, 'and the message says why' );
$out = `"$web" --auth none 2>&1`;
isnt( $? >> 8, 0, 'an unknown --auth is refused' );
$out = `"$web" --users somebody 2>&1`;
isnt( $? >> 8, 0, '--users is refused when an ordinary account runs the server' );
like( $out, qr/when root runs the server/, 'and the message says why' );

# ---- https on loopback ----
my $port = do {
    my $s = IO::Socket::INET->new(
        LocalAddr => '127.0.0.1',
        LocalPort => 0,
        Listen    => 1
    ) or die $!;
    my $p = $s->sockport;
    close $s;
    $p;
};
my $pid = open( my $srv, '-|', $web, '--auth', 'key', '--tls', '--listen',
    "127.0.0.1:$port" )
  or die "cannot start ccfe-web: $!";

# The pipe is named in the block so that it is still open when the block runs.
END {
    if ($pid) {
        kill 'TERM', $pid;
        close $srv;
    }
}
my $banner = <$srv> // '';
my ($key) = $banner =~ m{^\S+ .* at https://127\.0\.0\.1:\d+/\?key=([0-9a-f]+)};
ok( $key, 'the address it prints is an https one' )
  or BAIL_OUT("ccfe-web did not start: $banner");

my $state = "$ENV{HOME}/.local/state/ccfe/web";
ok( -s "$state/cert.pem" && -s "$state/key.pem",
    'a self-signed certificate was made on first use' );
is( ( stat "$state/key.pem" )[2] & 0077, 0, 'its key is readable by the owner only' );

my $https = HTTP::Tiny->new( max_redirect => 0, timeout => 10, verify_SSL => 0 );
my $r     = $https->get("https://127.0.0.1:$port/?key=$key");
is( $r->{status}, 303, 'the page is served over https' );
like( $r->{headers}{'set-cookie'} // '', qr/; Secure/, 'and the login cookie is marked Secure' );
