#!/usr/bin/perl
#
# The documentation agrees with the program on the points that are cheap to
# check: every action verb and every configuration parameter the program knows
# is described in a man page, no shipped file cites a local task reference, the
# files the README names exist, the archived planning documents are where the
# README says, and the man pages render without a groff warning.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/lib";
use File::Find;
use File::Spec;
use Test::More;

my $root = File::Spec->rel2abs("$Bin/../..");
my $src  = "$root/src";

use lib "$Bin/../lib";
use CCFE::Action ();

sub slurp {
    my ($f) = @_;
    open( my $fh, '<', $f ) or die "$f: $!";
    local $/;
    return scalar <$fh>;
}

# ---- every verb of the dispatch table is in ccfe_menu(5) -------------------
my $menu_man = slurp("$src/man/ccfe_menu.5");
my @verbs    = sort keys %CCFE::Action::VERB;
ok( scalar @verbs, 'the verb table is not empty' );
for my $v (@verbs) {
    like( $menu_man, qr/^\.B \Q$v\E\s*$/m,
        "verb '$v' has an entry in ccfe_menu(5)" );
}

# ---- every configuration parameter ccfe.pl reads is in ccfe.conf(5) --------
my $code = slurp("$src/ccfe.pl");
my ($load) = $code =~ /(\nsub load_config \{.*?\n\}\n)/s;
ok( $load, 'found load_config' );
my %section = map { $_ => 1 } qw(
  global browser_global form_global menu_global field_attr active_field_attr
  variables keymap
);
my %key;
$key{ lc $1 }++ while $load =~ m{/\^([A-Z][A-Z_0-9]*)\$/}g;
my ($maps) = join '',
  $code =~ /(my %(?:FIELD|ACTIVE_FIELD|MENU|BROWSER)_ATTR_MAP = \(.*?\n\);)/gs;
$key{ lc $1 }++ while $maps =~ /^\s+([A-Z_]+)\s+=>/mg;
$key{field_pad}++;
ok( scalar( keys %key ) > 30, 'collected the configuration parameters' );
my $conf_man = slurp("$src/man/ccfe.conf.5");
for my $k ( sort keys %key ) {
    if ( $section{$k} ) {
        like( $conf_man, qr/\b\Q$k\E\b/, "section '$k' is in ccfe.conf(5)" );
    }
    else {
        like( $conf_man, qr/^\.SS \Q$k\E\s*$/m,
            "parameter '$k' has a heading in ccfe.conf(5)" );
    }
}

# ---- no local task references in shipped files -------------------------------
my @shipped;
for my $f (
    qw(README.MD MIGRATION.md CHANGELOG.md Dockerfile dist/README.md
    .perlcriticrc .perlcriticrc-ccfe packaging/README.md)
  )
{
    push @shipped, "$root/$f" if -f "$root/$f";
}
find(
    sub {
        if ( -d $_ and $_ eq 'website-mirror' ) {
            $File::Find::prune = 1;
            return;
        }
        return unless -f $_ and !-l $_;
        return if $_ eq 'ChangeLog' or $File::Find::name =~ /\.(?:png|gz)$/;
        push @shipped, $File::Find::name;
    },
    "$root/src", "$root/packaging"
);
# Local task references (the feature-request and technical-debt lists) and the
# names of the planning milestones, phases and sections that are archived under
# docs/history: a comment says what the code does, or points at the archive.
my $LOCAL_REF = qr{
    FEATURE-REQUESTS | \bCX-\d+ | \bTD-\d+
  | ROADMAP\s+M\d | \bM\d+\s+(?:Phase|audit|de-globalisation)
  | \bPhases?\s+\d | REFACTOR\.md,?\s+(?:section|§) | §\s?\d
  | \([AB]\d\) | \bA\d\s+->\s+B\d
}x;
my @bad;
for my $f (@shipped) {

    next if $f eq __FILE__ or $f =~ m{/78-docs\.t$};
    next if -B $f;
    my $text = slurp($f);
    my $n    = 0;
    for my $line ( split /\n/, $text ) {
        $n++;
        push @bad, "$f:$n" if $line =~ $LOCAL_REF;
    }
}
is_deeply( \@bad, [], 'no shipped file cites a local task reference or a milestone name' )
  or diag join "\n", @bad;

# ---- the archived planning documents ------------------------------------------
for my $d (qw(ROADMAP REFACTOR M7-CTX-PLAN M8-AUDIT TECH-DEBT)) {
    ok( -f "$root/docs/history/$d.md", "docs/history/$d.md exists" );
    ok( !-e "$root/$d.md",             "$d.md is no longer at the top" );
}
my @stale;
for my $f (@shipped) {
    next if -B $f or $f =~ m{/78-docs\.t$};
    my $n = 0;
    for my $line ( split /\n/, slurp($f) ) {
        $n++;
        push @stale, "$f:$n"
          if $line =~ m{(?<![/\w-])(?:ROADMAP|REFACTOR|M7-CTX-PLAN|M8-AUDIT|TECH-DEBT)\.md};
    }
}
is_deeply( \@stale, [], 'planning documents are named by their docs/history path' )
  or diag join "\n", @stale;

# ---- paths the README names exist --------------------------------------------
my $readme = slurp("$root/README.MD");
my %seen;
my @missing;
while ( $readme =~ /`([^`\s]+)`/g ) {
    my $p = $1;
    $p =~ s/[.,;:]+$//;
    next if $seen{$p}++;
    next if $p =~ m{[<>\$~*\{\}=()|]} or $p =~ m{^/} or $p =~ /^-/;
    next unless $p =~ m{^(?:src|docs|packaging|dist|docker)/}
      or $p =~ m{^[\w.-]+\.(?:md|MD)$};
    push @missing, $p unless -e "$root/$p";
}
is_deeply( \@missing, [], 'every path the README names exists' )
  or diag join "\n", @missing;

# ---- the man pages render without a warning ----------------------------------
SKIP: {
    my $groff = `command -v groff 2>/dev/null`;
    chomp $groff;
    skip 'groff is not installed', 7 unless $groff;
    for my $page (qw(ccfe.1 ccfe-gen.1 ccfe-web.1 ccfe.conf.5 ccfe_form.5 ccfe_menu.5 ccfe_help.5))
    {
        my $out = `groff -t -man -ww -Tutf8 -z "$src/man/$page" 2>&1`;
        is( $out, '', "$page renders without a groff warning" );
    }
}

done_testing;
