#!/usr/bin/perl
#
# CCFE::Filter (the output filter of a run: action) and the `filter` attribute
# of menu items and forms.
#
# A run: action may name a filter.  The built-in `json` turns JSON into a
# readable table (array of objects), key: value lines (object) or one line per
# scalar; any other value is a command line run without a shell, with the raw
# stdout on its stdin.  A filter that fails never loses the output.
#
use strict;
use warnings;
use utf8;
use Test::More;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use Encode qw(encode);

use_ok('CCFE::Filter') or BAIL_OUT('cannot load CCFE::Filter');
use_ok('CCFE::MenuFile');
use_ok('CCFE::FormFile');

sub j { my ($t) = @_; my ( $l, $e ) = CCFE::Filter::json_lines($t); return ( $l, $e ); }

# ---- json: array of objects -> aligned table ----------------------------
{
    my ($l) = j('[{"name":"web","state":"ok"},{"name":"database","state":"down"}]');
    is_deeply(
        $l,
        [ 'name      state', '--------  -----', 'web       ok', 'database  down' ],
        'array of objects: aligned table with header and rule'
    );
}
{
    my ($l) = j('[{"a":1},{"b":2,"a":3},{"c":null}]');
    is( $l->[0], 'a  b  c', 'columns are the union of keys, first-seen order' );
    is( $l->[2], '1', 'a missing key is an empty cell (trailing blanks trimmed)' );
    is( $l->[3], '3  2', 'second row' );
    is( scalar(@{$l}), 5, 'header + rule + 3 rows' );
}
{
    my ($l) = j('[{"n":"x","v":true,"w":false,"f":1.5}]');
    like( $l->[2], qr/^x\s+true\s+false\s+1\.5$/, 'booleans and numbers print plainly' );
}
{
    my ($l) = j('[{"k":"a","nested":{"x":[1,2],"y":"z"}}]');
    like( $l->[2], qr/\{"x":\[1,2\],"y":"z"\}/, 'a nested value is compact JSON, document order' );
}
{
    my ($l) = j(qq([{"k":"line1\\nline2\\ttab"}]));
    is( scalar(@{$l}), 3, 'a newline inside a cell does not add a row' );
    unlike( $l->[2], qr/[\n\t]/, '  and control characters are not passed through' );
}

# ---- json: object -> key: value lines ------------------------------------
{
    my ($l) = j('{"status":"ok","count":3,"checks":[{"name":"a"}],"none":null}');
    is_deeply(
        $l,
        [ 'status: ok', 'count: 3', 'checks: [{"name":"a"}]', 'none: null' ],
        'object: key: value lines in document order, nested as compact JSON'
    ) or diag explain $l;
}

# ---- json: other shapes --------------------------------------------------
{
    my ($l) = j('[]');
    is_deeply( $l, ['(empty)'], 'empty array' );
    ($l) = j('{}');
    is_deeply( $l, ['(empty)'], 'empty object' );
    ($l) = j('["a","b",3,{"x":1}]');
    is_deeply( $l, [ 'a', 'b', '3', '{"x":1}' ], 'array of scalars: a line each' );
    ($l) = j('[{"a":1},"stray"]');
    is_deeply( $l, [ '{"a":1}', 'stray' ], 'mixed array: a line each, nothing dropped' );
    ($l) = j('"just text"');
    is_deeply( $l, ['just text'], 'a bare string' );
    ($l) = j("  [1]  \n\n");
    is_deeply( $l, ['1'], 'surrounding whitespace is fine' );
}

# ---- json: invalid ---------------------------------------------------------
for my $bad ( '', '   ', 'not json', '{"a":', '[1,2' , '{"a":1} trailing' ) {
    my ( $l, $e ) = j($bad);
    ok( !defined $l && length( $e // '' ), "invalid JSON rejected: '$bad'" );
}

# ---- json: unicode ---------------------------------------------------------
{
    my $in = encode( 'UTF-8', "[{\"n\":\"caf\x{e9}\",\"s\":\"ok\"},{\"n\":\"abc\",\"s\":\"\x{2603}\"}]" );
    my ($l) = j($in);
    is( $l->[2], encode( 'UTF-8', "caf\x{e9}  ok" ), 'UTF-8 in, UTF-8 out' );
    is( $l->[3], encode( 'UTF-8', "abc   \x{2603}" ), 'columns align by characters, not bytes' );
    my ($e) = j(encode( 'UTF-8', "{\"k\":\"\x{2603}\"}" ));
    is_deeply( $e, [ encode( 'UTF-8', "k: \x{2603}" ) ], 'object value with unicode' );
}

# ---- apply ----------------------------------------------------------------
{
    my $r = CCFE::Filter::apply( 'json', qq([{"a":1}]\n) );
    ok( $r->{ok}, 'apply: builtin json ok' );
    is_deeply( $r->{lines}, [ 'a', '-', '1' ], '  lines' );

    $r = CCFE::Filter::apply( ' json ', '{"a":1}' );
    ok( $r->{ok}, 'apply: surrounding blanks around the name are ignored' );

    $r = CCFE::Filter::apply( 'json', 'plain text' );
    ok( !$r->{ok} && length $r->{notice}, 'apply: invalid JSON is a failure with a notice' );
    unlike( $r->{notice}, qr/\n/, '  and the notice is one line' );

    $r = CCFE::Filter::apply( 'tr a-z A-Z', "abc\ndef\n" );
    ok( $r->{ok}, 'apply: external filter runs' );
    is_deeply( $r->{lines}, [ 'ABC', 'DEF' ], '  stdin in, stdout lines out' );

    $r = CCFE::Filter::apply( 'cat', "no newline at end" );
    is_deeply( $r->{lines}, ['no newline at end'], 'a last line without newline is kept' );

    $r = CCFE::Filter::apply( 'sh -c "exit 3"', "x\n" );
    ok( !$r->{ok}, 'apply: non-zero exit is a failure' );
    like( $r->{notice}, qr/\b3\b/, '  the notice names the status' );

    $r = CCFE::Filter::apply( 'no-such-filter-program-xyz', "x\n" );
    ok( !$r->{ok} && $r->{notice} =~ /no-such-filter-program-xyz/, 'apply: missing program is a failure naming it' );

    $r = CCFE::Filter::apply( 'echo $HOME ; id', "x\n" );
    unlike( join( '', @{ $r->{lines} || [] } ), qr/uid=|\/home|\/tmp/, 'apply: no shell, metacharacters are plain arguments' );

    $r = CCFE::Filter::apply( 'cat', "line\n" x 20000 );
    ok( $r->{ok} && @{ $r->{lines} } == 20000, 'apply: a large input does not deadlock' );

    $r = CCFE::Filter::apply( 'sleep 5', "x\n", { timeout => 1 } );
    ok( !$r->{ok} && $r->{notice} =~ /time/i, 'apply: a filter that hangs is stopped' );

    $r = CCFE::Filter::apply( '', "x\n" );
    ok( !$r->{ok}, 'apply: an empty filter command is a failure' );
}

# ---- apply under restriction ------------------------------------------------
{
    my @seen;
    my $deny = sub { push @seen, $_[0]; return { why => 'denied', argv => [] } };
    my $r = CCFE::Filter::apply( 'cat', "x\n", { resolve => $deny } );
    ok( !$r->{ok} && @seen == 1, 'restricted: a refused program does not run' );
    my $r2 = CCFE::Filter::apply( 'json', '[1]', { resolve => $deny } );
    ok( $r2->{ok} && @seen == 1, 'restricted: the builtin json is always allowed' );
    my $allow = sub { return { why => 'ok', abs => '/bin/cat', argv => ['cat'] } };
    my $r3 = CCFE::Filter::apply( 'cat -n', "hello\n", { resolve => $allow } );
    is_deeply( $r3->{lines}, ['hello'], 'restricted: the resolved program and argv run' );
    my $nf = sub { return { why => 'notfound', argv => ['x'] } };
    ok( !CCFE::Filter::apply( 'x', "x\n", { resolve => $nf } )->{ok}, 'restricted: not found is a failure' );
}

# ---- parsers: the filter attribute -------------------------------------------
{
    my ( $m, $st ) = CCFE::MenuFile::parse(<<'M');
title { T }
item {
  id = A
  descr = Alpha
  action = run:echo '[]'
  filter = json
}
item {
  id = B
  descr = Beta
  action = run:echo hi
}
item {
  id = C
  descr = Gamma
  action = run:echo hi
  filter = jq -r '.[] | .name'
}
M
    is( $st, 'ok', 'menu with filter attribute parses' );
    is( $m->{items}[0]{filter}, 'json', 'item filter = json' );
    ok( !defined $m->{items}[1]{filter}, 'an item without filter has none' );
    is( $m->{items}[2]{filter}, q{jq -r '.[] | .name'}, 'an external filter keeps its whole command line' );
    is( $m->{items}[0]{action}, q{run:echo '[]'}, 'the action is unaffected' );
}
{
    my %opt = ( bool => {}, type => {}, sep_type => {}, separator => 99, no => 0 );
    my ( $f, $st, $w ) = CCFE::FormFile::parse(
        "title { T }\nfilter { json }\naction { run:echo '{}' }\n", \%opt );
    is( $st, 'ok', 'form with filter block parses' );
    is( $f->{filter}, 'json', 'form filter { json }' );
    is( $f->{action}, q{run:echo '{}'}, 'the form action is unaffected' );
    is_deeply( $w, [], '  no warnings' );
    ( $f, $st ) = CCFE::FormFile::parse( "title { T }\naction { run:true }\n", \%opt );
    ok( !defined $f->{filter}, 'a form without filter has none' );
}

# ---- json: a table aligns by display width, not character count --------------
{
    require POSIX;
    my $loc = POSIX::setlocale( POSIX::LC_CTYPE(), 'C.UTF-8' ) || POSIX::setlocale( POSIX::LC_CTYPE(), 'en_GB.UTF-8' );
    my $can = $loc && $CCFE::Filter::HAVE_CHARWIDTH && Text::CharWidth::mbswidth( encode( 'UTF-8', "\x{65e5}\x{672c}" ) ) == 4;
  SKIP: {
        skip 'no Text::CharWidth or no UTF-8 locale', 3 unless $can;
        my ($l) = j( encode( "UTF-8", '[{"n":"日本","s":"ok"},{"n":"abcd","s":"x"},{"n":"日本語x","s":"y"}]' ) );
        my @t = map { Encode::decode( 'UTF-8', $_ ) } @{$l};
        is( $t[0], "n        s", 'the header is padded to the display width of the widest cell' );
        is( $t[2], "日本     ok", 'a row of wide characters is padded by display columns' );
        is( $t[4], "日本語x  y", 'the widest cell sets the column' );
    }
}
{
    local $CCFE::Filter::HAVE_CHARWIDTH = 0;
    my ($l) = j( encode( "UTF-8", '[{"n":"日本","s":"ok"},{"n":"abcd","s":"x"}]' ) );
    my @t = map { Encode::decode( 'UTF-8', $_ ) } @{$l};
    is( $t[2], '日本    ok', 'without Text::CharWidth the width is the character count' );
}

done_testing;
