#!/usr/bin/perl
#
# Quoted substitution under restricted mode (-R / restricted = yes).
#
# system: and exec: run as argv there, split by shellwords.  The quoted form
# of a value must come out of that parser as the same single argument, whatever
# the value holds: blanks, ', ", \, $, ;, & and |.  The command is the
# allowlisted printf, which prints each argument in angle brackets.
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
plan skip_all => 'Curses not installed' unless eval { require Curses; 1 };
plan skip_all => 'no installer'         unless -f "$src/install.sh";
plan skip_all => 'running as root (write checks are meaningless)' if $> == 0;

my $prefix = tempdir( CLEANUP => 1 );
my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install failed: $log" unless $? == 0 && -x "$prefix/bin/ccfe";

my $marker = "$prefix/PWNED";
$ENV{CCFE_T_M} = $marker;    ## no critic (Variables::RequireLocalizedPunctuationVars)

open( my $cf, '>>', "$prefix/etc/ccfe.conf" ) or plan skip_all => "conf: $!";
print {$cf} "\nglobal {\n  restricted = yes\n  restricted_allow = printf\n}\n";
close($cf);

my $objs = "$prefix/share/ccfe/objects/ccfe";

# One value per field, each shown by the same printf.
my @values = (
    [ A => q{two words} ],
    [ B => q{it's} ],
    [ C => q{say "hi"} ],
    [ D => q{back\\slash} ],
    [ E => q{$HOME $(id)} ],
    [ F => q{a;b|c&d} ],
);
my $fields = join '', map {
    my ( $id, $v ) = @$_;
    "field {\n  id = $id\n  len = 30\n  type = STRING\n  default = const:$v\n  label = $id\n}\n"
} @values;
my $args = join ' ', map { "%{$_->[0]}" } @values;

for my $verb ( 'system(wait_key)', 'exec' ) {
    my $n = $verb =~ /^(\w+)/ ? $1 : $verb;
    open( my $fh, '>', "$objs/r$n.form" ) or die "write: $!";
    print {$fh} "title { Restricted $n }\n$fields"
      . "action { $verb: printf '<%s>' $args }\n";
    close($fh);
}

# Objects must be non-writable for the trust rule.
system( 'chmod', '-R', 'go-w', "$prefix/etc", "$prefix/share/ccfe/objects" );
system( 'chmod', 'a-w', "$prefix/share/ccfe/objects/ccfe" );

plan tests => 5;

my $want = join '', map { "<$_->[1]>" } @values;
for my $n (qw(system exec)) {
    my $pty = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", "r$n" );
    $pty->pump(1.4);
    $pty->send("\r");
    $pty->pump(1.5);
    my $s = $pty->screen;
    $s =~ s/\s+//g;
    ( my $w = $want ) =~ s/\s+//g;
    like( $s, qr/\Q$w\E/, "$n: every value arrives as its own single argument" );
    $pty->send(" ");
    $pty->pump(0.3);
    for ( 1 .. 3 ) { $pty->send("\e"); $pty->pump(0.2); }
}
ok( !-e $marker, 'no value ran a command' );

system( 'chmod', '-R', 'u+w', $prefix );
CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
like( `"$prefix/bin/ccfe" -k rsystem 2>&1`, qr/^OK: form/m, 'the form parses' );
