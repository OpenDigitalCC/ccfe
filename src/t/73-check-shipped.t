#!/usr/bin/perl
#
# `ccfe -k -W` is clean over everything the repository ships (the menus and form
# directories under src/, the sysmon plugin, docker/objects), and the menu
# example in README.MD ("Writing your own") is read out of the file and passed
# through `-k`, so the documentation cannot drift from what CCFE accepts.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/lib";
use CCFE::Test::Env;    # hermetic HOME, strict skips
use File::Temp qw(tempdir);
use File::Copy qw(copy);
use Test::More;

my $src  = "$Bin/..";
my $root = "$src/..";

plan skip_all => 'Curses (libcurses-perl) not installed'
  unless eval { require Curses; 1 };
plan skip_all => "no installer at $src/install.sh" unless -f "$src/install.sh";

my $prefix = tempdir( CLEANUP => 1 );
my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install.sh failed: $log" unless $? == 0 && -x "$prefix/bin/ccfe";
my $bin = "$prefix/bin/ccfe";

my $home = "$prefix/home";
mkdir $home or die "mkdir $home: $!";
$ENV{HOME}            = $home;
$ENV{XDG_CONFIG_HOME} = "$home/.config";
$ENV{XDG_DATA_HOME}   = "$home/.local/share";
$ENV{XDG_STATE_HOME}  = "$home/.local/state";

sub check {
    my ( $dir, $name ) = @_;
    my $out = `"$bin" -W -l "$dir" -k "$name" 2>&1`;
    return ( $out, $? >> 8 );
}

# The names of the menus and forms a directory holds: NAME.menu (file or
# directory), NAME.form and NAME.d/FORM.form.
sub object_names {
    my ($dir) = @_;
    opendir( my $dh, $dir ) or die "opendir $dir: $!";
    my @names;
    for my $f ( sort readdir $dh ) {
        if    ( $f =~ /^(.+)\.menu$/ ) { push @names, $1 }
        elsif ( $f =~ /^(.+)\.form$/ ) { push @names, $1 }
        elsif ( $f =~ /^(.+\.d)$/ && -d "$dir/$f" ) {
            opendir( my $sub, "$dir/$f" ) or die "opendir $dir/$f: $!";
            push @names, map { "$f/$_" } map { /^(.+)\.form$/ ? $1 : () }
              sort readdir $sub;
        }
    }
    return @names;
}

my @trees = (
    [ 'src',           $src ],
    [ 'sysmon plugin', "$src/ccfe-plugin-sysmon" ],
    [ 'docker',        "$root/docker/objects" ],
);
for my $t (@trees) {
    my ( $label, $dir ) = @{$t};
    my @names = object_names($dir);
    cmp_ok( scalar(@names), '>', 0, "$label: finds objects to check" );
    for my $n (@names) {
        my ( $out, $rc ) = check( $dir, $n );
        is( $rc, 0, "$label: $n is clean under -W" ) or diag $out;
    }
}

# Nothing else in the repository holds objects (the website mirror is HTML).
my @stray = grep { !m{\A(?:src|docker/objects)/} }
  map { s{\A\Q$root\E/}{}r }
  split /\n/,
  `find "$root" -path "$root/tmp" -prune -o -path "$root/.git" -prune -o \\( -name '*.menu' -o -name '*.form' \\) -print`;
is( scalar(@stray), 0, 'no .menu/.form outside the trees checked above' )
  or diag "unchecked: @stray";

# The sysmon plugin's item grafts onto demo: check demo with it in place.
{
    my $dir = tempdir( DIR => $prefix, CLEANUP => 1 );
    system( 'cp', '-r', "$src/demo.menu", "$dir/demo.menu" ) == 0
      or die "cp demo.menu";
    copy( "$src/ccfe-plugin-sysmon/sysmon.item", "$dir/demo.menu/sysmon.item" )
      or die "copy sysmon.item: $!";
    my ( $out, $rc ) = check( $dir, 'demo' );
    is( $rc, 0, 'demo with the sysmon item grafted on is clean under -W' )
      or diag $out;
}

# --- the README example --------------------------------------------------
open( my $rf, '<', "$root/README.MD" ) or die "read README.MD: $!";
my $readme = do { local $/ = undef; <$rf> };
close($rf);

# Every fenced block that starts with `title {` is a menu or form shown to the
# reader; each one has to pass.
my @blocks;
while ( $readme =~ /^```[a-z]*\n(.*?)^```$/msg ) {
    my $b = $1;
    push @blocks, $b if $b =~ /\A\s*title\s*\{/;
}
cmp_ok( scalar(@blocks), '>=', 1, 'README.MD shows at least one menu example' );

my $dir = tempdir( DIR => $prefix, CLEANUP => 1 );
my $n   = 0;
for my $b (@blocks) {
    $n++;
    my $kind = $b =~ /^\s*(?:field|action)\s*\{/m ? 'form' : 'menu';
    my $name = "readme$n";
    open( my $fh, '>', "$dir/$name.$kind" ) or die "write $name: $!";
    print {$fh} $b;
    close($fh);
    my ( $out, $rc ) = check( $dir, $name );
    is( $rc, 0, "README.MD example $n ($kind) passes ccfe -k -W" ) or diag $out;
    like( $out, qr/^OK: \Q$kind\E "\Q$name\E" -- title "[^"]+"/m,
        '  and reports a title' );
}

# The "Writing your own" example in particular: three items, a title, and the
# command it tells the reader to run works on it.
my ($mytools) = grep { /My tools/ } @blocks;
ok( defined $mytools, 'the "Writing your own" menu is among the examples' );
if ( defined $mytools ) {
    open( my $fh, '>', "$dir/mytools.menu" ) or die "write mytools: $!";
    print {$fh} $mytools;
    close($fh);
    my ( $out, $rc ) = check( $dir, 'mytools' );
    like( $out, qr/3 item\(s\)/, '  it has its three items' );
}

done_testing;
