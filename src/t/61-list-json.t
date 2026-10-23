#!/usr/bin/perl
#
# Unit tests for CCFE::ListJSON, the pure part of the json(...) list_cmd
# source: the head parser and the JSON-to-list-entries conversion.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use Test::More;

require_ok('CCFE::ListJSON') or BAIL_OUT('cannot load CCFE::ListJSON');

sub head { return CCFE::ListJSON::parse_head(shift) }

# ---- the head ------------------------------------------------------------
my ( $s, $e ) =
  head('json(value=name,descr=host,path=agents):cat /tmp/x');
is( $e, undef, 'full head parses' );
is_deeply(
    $s,
    {
        value   => 'name',
        descr   => 'host',
        path    => 'agents',
        type    => 'single-val',
        command => 'cat /tmp/x'
    },
    '  options, default list type single-val, command'
);

( $s, $e ) = head('json(value=check):printf "[]"');
is( $s->{command}, 'printf "[]"', 'value only: command kept whole' );
ok( !exists $s->{path} && !exists $s->{descr}, '  path and descr absent' );

( $s, $e ) = head('JSON( value = n , path = a.b ):multi-val:echo a:b');
is( $e, undef, 'explicit list type, spaces, any case' );
is( $s->{type},    'multi-val', '  type taken' );
is( $s->{command}, 'echo a:b',  '  command keeps its colons' );
is( $s->{path},    'a.b',       '  dotted path kept' );

( $s, $e ) = head('json(value=n):single-val:cat f');
is( $s->{command}, 'cat f', 'explicit single-val' );

for my $bad (
    [ 'json(descr=d):cat f',         qr/value=KEY option is required/ ],
    [ 'json():cat f',                qr/value=KEY option is required/ ],
    [ 'json(value=a,bogus=b):cat f', qr/unknown option "bogus"/ ],
    [ 'json(value=a,value=b):cat f', qr/given twice/ ],
    [ 'json(value=):cat f',          qr/has no value/ ],
    [ 'json(value):cat f',           qr/has no value/ ],
    [ 'json(value=a,path=x..y):cat', qr/empty element/ ],
    [ 'json(value=a)',               qr/expected json/ ],
    [ 'json(value=a):',              qr/no command/ ],
    [ 'json(value=a):multi-val:',    qr/no command/ ],
    [ 'command:single-val:ls',       qr/expected json/ ],
  )
{
    ( $s, $e ) = head( $bad->[0] );
    ok( !defined $s && ( $e // '' ) =~ $bad->[1], "rejected: $bad->[0]" )
      or diag( $e // 'no error' );
}
ok( CCFE::ListJSON::is_json('json(value=a):x'),     'is_json: yes' );
ok( !CCFE::ListJSON::is_json('command:single-val:x'), 'is_json: no' );

# ---- entries -------------------------------------------------------------
sub ent {
    my ( $text, %o ) = @_;
    return CCFE::ListJSON::entries( $text, { value => 'name', %o } );
}

my ( $l, $err ) = ent(
    '{"agents":[{"name":"web-01","host":"10.0.0.5"},{"name":"db-01","host":"10.0.0.6"}]}',
    descr => 'host',
    path  => 'agents'
);
is( $err, undef, 'path into an object: no error' );
is_deeply( $l, [ 'web-01 10.0.0.5', 'db-01 10.0.0.6' ],
    '  value and description per element' );

( $l, $err ) = ent( '[{"name":"disk","description":"Disk"}]' );
is_deeply( $l, ['disk'], 'no descr option: value only' );

( $l, $err ) = ent( '[{"name":"a"},{"name":"b","host":null}]', descr => 'host' );
is_deeply( $l, [ 'a', 'b' ], 'missing or null description: no description' );

( $l, $err ) = ent( '["x","y z"]' );
is_deeply( $l, [ 'x', 'y\\ z' ], 'scalar elements; blanks in a value escaped' );

( $l, $err ) = ent( '[{"name":"a"},{"name":"a"},{"name":"b"},{"name":"a"}]' );
is_deeply( $l, [qw(a a b a)], 'duplicates kept, in order' );

( $l, $err ) = ent( '[{"name":7},{"name":2.5},{"name":0},{"name":true}]' );
is_deeply( $l, [ '7', '2.5', '0', 'true' ], 'numbers and booleans as values' );

( $l, $err ) = ent( q([{"name":"caf\\u00e9","d":"na\\u00efve \\u2713"}]), descr => q(d) );
is_deeply(
    $l,
    [ "caf\xc3\xa9 na\xc3\xafve \xe2\x9c\x93" ],
    'non-ASCII becomes UTF-8 bytes, as command output does'
);
( $l, $err ) = ent("[{\"name\":\"caf\xc3\xa9\"}]");
is_deeply( $l, ["caf\xc3\xa9"], 'raw UTF-8 input decodes to the same bytes' );

( $l, $err ) = ent( '[{"name":"a\nb","d":"x\r\ny"}]', descr => 'd' );
is_deeply( $l, ['a\\ b x y'], 'line breaks become blanks: one entry, one line' );

( $l, $err ) = ent( '[{"name":"a","d":{"k":1}}]', descr => 'd' );
is_deeply( $l, ['a'], 'a non-scalar description is ignored' );

( $l, $err ) = ent('[]');
is_deeply( [ $l, $err ], [ [], undef ], 'empty array: empty list, no error' );

# ---- errors never die ----------------------------------------------------
my @cases = (
    [ 'missing value key', '[{"x":1}]', {}, qr/element 1 has no "name" key/ ],
    [ 'null value', '[{"name":null}]', {}, qr/element 1 has no "name" key/ ],
    [ 'second element missing', '[{"name":"a"},{"nom":"b"}]', {},
        qr/element 2 has no/ ],
    [ 'value not a scalar', '[{"name":["a"]}]', {}, qr/not a scalar/ ],
    [ 'wrong path', '{"agents":[]}', { path => 'nodes' },
        qr/path "nodes" not found/ ],
    [ 'path deeper than data', '{"a":{"b":[]}}', { path => 'a.c.d' },
        qr/path "a.c" not found/ ],
    [ 'path through an array', '{"a":[1]}', { path => 'a.b' },
        qr/path "a.b" not found/ ],
    [ 'top level is an object', '{"agents":[]}', {}, qr/top level is not an array/ ],
    [ 'path is not an array', '{"a":"s"}', { path => 'a' },
        qr/"a" is not an array/ ],
    [ 'invalid JSON', '[{"name":', {}, qr/invalid JSON/ ],
    [ 'not JSON at all', 'hello there', {}, qr/invalid JSON/ ],
    [ 'empty output', '', {}, qr/invalid JSON/ ],
    [ 'null element', '[null]', {}, qr/element 1 is null/ ],
    [ 'nested array element', '[[1]]', {}, qr/neither an object nor a scalar/ ],
);
for my $c (@cases) {
    my ( $name, $text, $o, $re ) = @$c;
    my ( $r, $m ) = eval { ent( $text, %$o ) };
    is( $@, '', "$name: does not die" );
    ok( !defined $r && ( $m // '' ) =~ $re, "$name: reported" )
      or diag( $m // 'no error' );
}
unlike( ( ent('[{"name":')  )[1], qr/\bline \d+|\bat \//, 'error text has no Perl location' );

# ---- any value round-trips through a chooser line ---------------------------
# entries() writes the line, split_entry() is what the value chooser reads it
# with: the value comes back as it was, the description apart from it.
{
    require JSON::PP;
    my @values = (
        'plain',
        'two words',
        'trailing\\',
        'double\\\\',
        '\\',
        'back\\ slash then blank',
        'a\\ b',
        "tab\there",
        ' leading',
        'trailing ',
        'mid\\dle',
        'C:\\dir\\',
        'x\\\\ y',
    );
    my $json = JSON::PP->new->canonical;
    for my $v (@values) {
        for my $with_descr ( 0, 1 ) {
            my $text = $json->encode( [ { name => $v, d => 'the descr' } ] );
            my ( $l, $err ) = ent( $text, ( $with_descr ? ( descr => 'd' ) : () ) );
            my ( $name, $descr ) = CCFE::ListJSON::split_entry( $l->[0] );
            ( my $show = $v ) =~ s/\t/<TAB>/g;
            is( $name, $v, "round trip: value \"$show\"" . ( $with_descr ? ' with a description' : '' ) );
            is( $descr // '', $with_descr ? 'the descr' : '', '  and its description' );
        }
    }
}

# split_entry on lines written by hand (unchanged for the old forms)
is_deeply( [ CCFE::ListJSON::split_entry('First\\ value Descr one') ], [ 'First value', 'Descr one' ], 'split_entry: an escaped blank stays in the value' );
is_deeply( [ CCFE::ListJSON::split_entry('Val3 Descr3') ], [ 'Val3', 'Descr3' ], '  a plain pair' );
is_deeply( [ CCFE::ListJSON::split_entry('C:\\dir x') ], [ 'C:\\dir', 'x' ], '  a backslash before a letter is a backslash' );
is_deeply( [ CCFE::ListJSON::split_entry('only') ], [ 'only', undef ], '  no description' );

done_testing;
