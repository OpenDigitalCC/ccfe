#!/usr/bin/perl
#
# `ccfe -k` and the load-time trace report the old items that quoted
# substitution changes: a %{ID} already inside shell quotes, and a field option
# that ends in a quote character.  Every shipped form must come out clean.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/lib";
use File::Find ();
use File::Temp qw(tempdir);
use Test::More;

my $src = "$Bin/..";

use CCFE::Test::Pty;
use CCFE::Test::LogGate;
CCFE::Test::Pty->require_pty;
plan skip_all => 'Curses not installed' unless eval { require Curses; 1 };
plan skip_all => 'no installer'         unless -f "$src/install.sh";

my $prefix = tempdir( CLEANUP => 1 );
my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install failed: $log" unless $? == 0 && -x "$prefix/bin/ccfe";

my $bin  = "$prefix/bin/ccfe";
my $objs = "$prefix/share/ccfe/objects/ccfe";

sub put {
    my ( $name, $text ) = @_;
    open( my $fh, '>', "$objs/$name" ) or die "write $name: $!";
    print {$fh} $text;
    close($fh);
}

put( 'q1.form', <<'FORM' );
title { Quoted placeholder }
field {
  id    = X
  len   = 10
  type  = STRING
  label = X
}
action { run:
  echo 'one: %{X}'
  echo "two: %{X}"
}
FORM
put( 'q2.form', <<'FORM' );
title { Option ending in a quote }
field {
  id     = OPTF
  len    = 10
  type   = STRING
  option = -c"
  label  = O
}
action { run:echo %{OPTF} }
FORM
put( 'q3.form', <<'FORM' );
title { Raw and unquoted are fine }
field {
  id    = Y
  len   = 10
  type  = STRING
  label = Y
}
action { run:echo "$CCFE_FIELD_Y" %{Y} '%r{Y}' }
FORM
put( 'q4.form', <<'FORM' );
title { Quoted placeholder in init and list_cmd }
init { command: echo "Y=%{ARGV1}" }
field {
  id       = Y
  len      = 10
  type     = STRING
  list_cmd = command:single-val:echo '%{Y}'
  label    = Y
}
action { run:echo done }
FORM

sub check {
    my ($name) = @_;
    my $out = `"$bin" -k "$name" 2>&1`;
    return ( $out, $? >> 8 );
}

my ( $o, $rc ) = check('q1');
is( $rc, 0, 'a pre-quoted placeholder still parses (exit 0)' );
like( $o, qr/^WARNING: form "q1": \S*q1\.form:\d+: %\{X\} is inside shell quotes/m,
    '  -k warns with file and line' );
like( $o, qr/q1\.form:9:.*q1\.form:10:/s,
    '  ... for the single-quoted and the double-quoted use alike' );
like( $o, qr/remove the quotes.*%r\{X\}/s, '  and says what to do' );

( $o, $rc ) = check('q2');
like( $o, qr/q2\.form:\d+: field OPTF: option ends in a quote character/,
    'an option ending in a quote is reported' );
like( $o, qr/q2\.form:6:/, '  with the line of the option' );

( $o, $rc ) = check('q3');
unlike( $o, qr/WARNING/, 'unquoted, env-quoted and %r{} uses are clean' );
like( $o, qr/^OK: form "q3"/, '  and -k still says OK' );

( $o, $rc ) = check('q4');
my @w = $o =~ /^WARNING/mg;
is( scalar @w, 2, 'init and list_cmd templates are checked too' );

# Every shipped form is clean: the installed trees (demo, builder, login,
# sysmon plugin) and the docker objects.
sub forms_under {
    my ($root) = @_;
    my @f;
    File::Find::find(
        {
            no_chdir => 1,
            wanted   => sub {
                push @f, $File::Find::name if /\.form$/;
            }
        },
        $root
    );
    return sort @f;
}
my @bad;
my $n = 0;
for my $f ( forms_under($objs) ) {
    next if $f =~ m{/q\d\.form$};
    ( my $name = $f ) =~ s{^\Q$objs\E/}{};
    $name =~ s/\.form$//;
    my ( $out, $r ) = check($name);
    $n++;
    push @bad, "$name: $out" if $r != 0 or $out =~ /WARNING/;
}
cmp_ok( $n, '>', 10, "checked the installed forms ($n)" );
is_deeply( \@bad, [], '  none of them warns or fails' );

my $dockobj = tempdir( CLEANUP => 1 );
system( 'cp', '-r', "$src/../docker/objects", "$dockobj/ccfe" );
SKIP: {
    skip 'no docker objects in this tree', 2 unless -d "$dockobj/ccfe";
    my ( @dbad, $dn );
    for my $f ( forms_under("$dockobj/ccfe") ) {
        ( my $name = $f ) =~ s{^\Q$dockobj\E/ccfe/}{};
        $name =~ s/\.form$//;
        local $ENV{CCFE_OBJ_DIR} = $dockobj;
        my ( $out, $r ) = check($name);
        $dn++;
        push @dbad, "$name: $out" if $r != 0 or $out =~ /WARNING/;
    }
    cmp_ok( $dn // 0, '>', 0, 'checked the docker forms' );
    is_deeply( \@dbad, [], '  none of them warns or fails' );
}

# The load-time trace: one line per problem when the form is opened (-d logs
# it), none per run.
{
    my $pty = CCFE::Test::Pty->spawn( 80, 24, $bin, '-d', 'q1' );
    $pty->pump(1.5);
    $pty->send("\r");
    $pty->pump(1.2);
    $pty->send("\r");
    for ( 1 .. 3 ) { $pty->send("\e"); $pty->pump(0.2); }
    my $file = CCFE::Test::LogGate->log_file($prefix);
    open( my $lh, '<', $file ) or die "open $file: $!";
    my $text = do { local $/ = undef; <$lh> };
    close($lh);
    my @lines = $text =~ /(WARNING: form "q1": [^\n]*%\{X\} is inside shell quotes)/g;
    is( scalar @lines, 2, 'the log has each warning once, from the load (not per run)' );
}

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );
done_testing;
