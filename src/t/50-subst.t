#!/usr/bin/perl
#
# Unit tests for the pure CCFE::Subst substitution engine.
#
# Every %{...} substitution in ccfe.pl (form action, form-to-form chaining,
# list_cmd, init) goes through this module.  These drive it directly: the
# template engine (one pass, values never re-scanned), the field value
# formatter lifted from prepare_action (option / quote / multi-word /
# BOOLEAN / NULLBOOLEAN / ignore_unchgd), the word-wise variant used for
# form chaining, and the CCFE_FIELD_* environment export.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use Test::More;

require_ok('CCFE::Subst') or BAIL_OUT('cannot load CCFE::Subst');

# ---- substitute: the basics ---------------------------------------------
is( CCFE::Subst::substitute( 'echo %{A} %{B}', { A => 'x', B => 'y z' } ),
    'echo x y z', 'placeholders replaced by their values' );
is( CCFE::Subst::substitute( 'echo %{A} %{A}', { A => 'x' } ),
    'echo x x', '  every occurrence is replaced' );
is( CCFE::Subst::substitute( 'echo %{NOPE}', { A => 'x' } ),
    'echo %{NOPE}', '  an unknown id is left as written' );
is( CCFE::Subst::substitute( 'echo %{A}', { A => '' } ),
    'echo ', '  an empty value replaces with nothing' );
is( CCFE::Subst::substitute( 'no placeholders', { A => 'x' } ),
    'no placeholders', '  a template without placeholders is unchanged' );

# ---- one pass: values are never re-scanned ------------------------------
is( CCFE::Subst::substitute( '%{A}-%{B}', { A => '%{B}', B => 'bee' } ),
    '%{B}-bee', 'a value that looks like a placeholder is not expanded' );
is( CCFE::Subst::substitute( '%{ARGV1}|%{X}', { ARGV1 => '%{X}', X => 'v' } ),
    '%{X}|v', '  ARGV text typed as %{X} stays literal' );
is( CCFE::Subst::substitute( '%{*} %{*}', { '*' => 'A B' } ),
    'A B A B', '  %{*} is replaced everywhere, not just the first time' );

# ---- ids are literal, never regex ---------------------------------------
is( CCFE::Subst::substitute( '%{A.B} %{AxB}', { 'A.B' => '1', AxB => '2' } ),
    '1 2', 'regex metacharacters in an id are literal' );
is( CCFE::Subst::substitute( '%{A.B}', { AxB => '2' } ),
    '%{A.B}', '  an id never matches as a pattern' );
is( CCFE::Subst::substitute( '%{A+}', { A => 'x' } ),
    '%{A+}', '  A+ is not A' );

# ---- strip: unmatched ids removed ---------------------------------------
is( CCFE::Subst::substitute(
        'a %{ARGV1} b %{ARGV3} c %{F}', { ARGV1 => 'one' },
        strip => qr/\AARGV[1-9][0-9]*\z/
    ),
    'a one b  c %{F}',
    'strip removes unmatched ids of that shape and only those'
);

# ---- unknown options are refused ------------------------------------------
ok( !eval { CCFE::Subst::substitute( 'x', {}, bogus => 1 ); 1 },
    'an unknown option croaks' );

# ---- substitute_words: values stay single words -------------------------
is_deeply(
    [ CCFE::Subst::substitute_words(
            'demo.d/rec %{V} %{W}', { V => 'two words', W => 'x' }
        )
    ],
    [ 'demo.d/rec', 'two words', 'x' ],
    'substitute_words keeps a value with spaces as one word'
);
is_deeply(
    [ CCFE::Subst::substitute_words( ' a   %{E}  b ', { E => '' } ) ],
    [ 'a', 'b' ],
    '  leading/extra whitespace ignored; a word that becomes empty is dropped'
);
is_deeply(
    [ CCFE::Subst::substitute_words( 'f x%{V}y', { V => 'a b' } ) ],
    [ 'f', 'xa by' ],
    '  a placeholder inside a word stays inside that word'
);

# ---- field_value: the prepare_action formatter --------------------------
sub fv { CCFE::Subst::field_value( { kind => 'plain', changed => 1, @_ } ) }

is( fv( value => '  hi  ' ), '  hi  ' =~ s/^\s+|\s+$//gr,
    'no option: trimmed value, nothing added' );
is( fv( value => 'hi', option => '-f' ), ' -f hi', 'option gets a space' );
is( fv( value => 'hi', option => '--n=' ), ' --n=hi',
    '  an option ending in = joins directly' );
is( fv( value => '', option => '-f' ), '',
    '  an empty value drops the option too' );
is( fv( value => 'a b c', option => '-f' ), ' -f a -f b -f c',
    '  multi-word value repeats the option per word' );
is( fv( value => 'a b', option => '--n=' ), ' --n=a --n=b',
    '  ... and with = style' );
is( fv( value => 'a b', option => q{-f"} ), ' -f "a b"',
    '  a trailing double quote on the option quotes the whole value' );
is( fv( value => 'a b', option => q{-f'} ), q{ -f 'a b'},
    '  a trailing single quote likewise' );
is( fv( value => 'a b', option => q{--n="} ), ' --n="a b"',
    '  quote and = together' );

# a quote on one field must not leak into the next call
fv( value => 'a b', option => q{-f"} );
is( fv( value => 'a b', option => '-g' ), ' -g a -g b',
    '  the quote char of an earlier call does not stick' );

is( fv( value => 'x', option => '-f', changed => 0, ignore_unchgd => 1 ),
    '', 'ignore_unchgd: an unchanged field contributes nothing' );
is( fv( value => 'x', option => '-f', changed => 1, ignore_unchgd => 1 ),
    ' -f x', '  ... but a changed one does' );
is( fv( value => 'x', changed => 0 ), 'x',
    '  without ignore_unchgd the unchanged value is used' );

sub bv {
    CCFE::Subst::field_value(
        { kind => 'boolean', yes => 'YES', no => 'NO', @_ } );
}
is( bv( value => 'YES', option => '-v,-q' ), ' -v',
    'BOOLEAN yes -> first option' );
is( bv( value => 'NO', option => '-v,-q' ), ' -q',
    '  no -> second option' );
is( bv( value => 'NO', option => '-v' ), '',
    '  no with a single option -> nothing' );
is( bv( value => 'YES', option => '-v, -q' ), ' -v',
    '  whitespace around the comma is allowed' );
is( bv( value => 'NO', option => '-v, -q' ), ' -q', '  ... on both sides' );
is( bv( value => 'YES', option => '-v', changed => 0, ignore_unchgd => 1 ),
    '', '  ignore_unchgd applies to booleans' );

# A BOOLEAN field with no option list adds nothing, and says nothing.
{
    my @w;
    local $SIG{__WARN__} = sub { push @w, @_ };
    is( bv( value => 'YES' ),               '', 'BOOLEAN yes, no option list -> nothing' );
    is( bv( value => 'NO' ),                '', '  no, no option list -> nothing' );
    is( bv( value => 'YES', option => '' ), '', '  an empty option list -> nothing' );
    is_deeply( \@w, [], '  ... and no warning' );
}

sub nb {
    CCFE::Subst::field_value(
        { kind => 'nullboolean', yes => 'YES', no => 'NO', @_ } );
}
is( nb( value => 'YES', option => '--ssl' ), ' --ssl y',
    'NULLBOOLEAN yes -> option y' );
is( nb( value => 'NO', option => '--ssl' ), ' --ssl n',
    '  no -> option n' );
is( nb( value => '', option => '--ssl' ), '',
    '  neither -> nothing' );

# ---- export_env: current form's fields only -----------------------------
{
    my %env = ( PATH => '/bin', CCFE_FIELD_OLD => 'stale', CCFE_FIELD_HOST => 'h' );
    CCFE::Subst::export_env( \%env, { PORT => '22' } );
    is_deeply(
        \%env,
        { PATH => '/bin', CCFE_FIELD_PORT => '22' },
        'export_env removes every earlier CCFE_FIELD_* and sets the new ones'
    );
    CCFE::Subst::export_env( \%env, {} );
    is_deeply( \%env, { PATH => '/bin' }, '  an empty set leaves none behind' );
}

# ---- shell_quote: one word, whatever the value holds --------------------
use Text::ParseWords qw(shellwords);
my @hostile = (
    q{plain},         q{two words},   q{it's},       q{say "hi"},
    q{back\\slash},   q{$(touch X)},  q{`touch X`},  q{a;b},
    q{a|b},           q{a&b},         "line1\nline2", q{-rf},
    q{--opt=v},       q{},            q{  spaced  }, "caf\x{e9} \x{263a}",
    q{'},             q{''},          q{%{A}},       q{$HOME ${HOME}},
);
is( CCFE::Subst::shell_quote('a b'), q{'a b'}, 'shell_quote wraps in single quotes' );
is( CCFE::Subst::shell_quote(q{it's}), q{'it'\\''s'}, "  an embedded ' is written '\\''" );
is( CCFE::Subst::shell_quote(''), q{''}, '  an empty value is two quotes' );
for my $v (@hostile) {
    my $q = CCFE::Subst::shell_quote($v);
    my @w = shellwords($q);
    is_deeply( \@w, [$v], 'shellwords gives back the value: ' . ( $v =~ s{[^\x20-\x7e]}{?}gr ) );
}

# the real shell agrees (no marker file may appear)
{
    require File::Temp;
    my $d = File::Temp::tempdir( CLEANUP => 1 );
    for my $v (@hostile) {
        next if $v =~ /[^\x00-\x7f]/;
        my $cmd = 'cd ' . CCFE::Subst::shell_quote($d)
          . '; printf "[%s]" ' . CCFE::Subst::shell_quote($v);
        my $got = `$cmd`;
        is( $got, "[$v]", '/bin/sh prints exactly one argument: ' . ( $v =~ s{[^\x20-\x7e]}{?}gr ) );
    }
    ok( !-e "$d/X", '  and no command in a value ran' );
}

# ---- substitute: %r{} is the raw form -----------------------------------
is( CCFE::Subst::substitute( 'a %{A} b %r{A}', { A => q{'q'} }, raw => { A => 'r;x' } ),
    q{a 'q' b r;x}, '%r{ID} takes the raw text, %{ID} the quoted one' );
is( CCFE::Subst::substitute( '%r{A}', { A => 'v' } ), 'v',
    '  without a raw map %r{ID} falls back to the values' );
is( CCFE::Subst::substitute( '%r{NOPE}', { A => 'v' } ), '%r{NOPE}',
    '  an unknown %r{ID} is left as written' );
is( CCFE::Subst::substitute( 'a%r{ARGV2}b', {}, strip => qr/\AARGV[1-9][0-9]*\z/ ),
    'ab', '  strip applies to %r{ARGVn} too' );
is( CCFE::Subst::substitute( '%{ARGV1}%r{ARGV1}', { ARGV1 => '%r{X}' }, raw => { ARGV1 => '%{X}' } ),
    '%r{X}%{X}', '  inserted values are still never scanned' );

# ---- field_value(quote => 1) ---------------------------------------------
sub qv { CCFE::Subst::field_value( { kind => 'plain', changed => 1, @_ }, quote => 1 ) }
is( qv( value => 'a b' ), q{'a b'}, 'quoted: no option, one word with the blank kept' );
is( qv( value => '' ), q{''}, '  an empty value is \'\'' );
is( qv( value => q{x'; touch X; '} ), q{'x'\\''; touch X; '\\'''}, '  hostile text stays inside the quotes' );
is( qv( value => '-rf' ), q{'-rf'}, '  a leading dash is still one word' );
is( qv( value => 'hi', option => '-f' ), q{ -f 'hi'}, 'option text stays literal, the value is quoted' );
is( qv( value => 'hi', option => '--n=' ), q{ --n='hi'}, '  = style joins directly' );
is( qv( value => 'a b', option => '-f' ), q{ -f 'a b'}, '  a single-value field with blanks is one value' );
is( qv( value => '', option => '-f' ), '', '  an empty value drops the option' );
is( qv( value => 'a b  c', multi => ' ' ), q{'a' 'b' 'c'}, 'multi-value: one word per value' );
is( qv( value => 'a b', multi => ' ', option => '-f' ), q{ -f 'a' -f 'b'}, '  option repeated per value' );
is( qv( value => 'a b', multi => ' ', option => '--n=' ), q{ --n='a' --n='b'}, '  ... = style too' );
is( qv( value => "x y,z'q", multi => ',' ), q{'x y' 'z'\\''q'}, '  split on the field separator only' );
is( qv( value => '', multi => ' ' ), '', '  no values, no words' );
is( qv( value => 'a b', option => q{-f"} ), q{ -f 'a b'}, 'a legacy trailing quote on the option is dropped' );
is( qv( value => 'x', option => '-f', changed => 0, ignore_unchgd => 1 ), '', 'ignore_unchgd still contributes nothing' );
is( CCFE::Subst::field_value( { kind => 'boolean', yes => 'YES', no => 'NO', value => 'YES', option => '-v,-q' }, quote => 1 ),
    ' -v', 'BOOLEAN keeps its literal option' );
is( CCFE::Subst::field_value( { kind => 'nullboolean', yes => 'YES', no => 'NO', value => 'NO', option => '--ssl' }, quote => 1 ),
    ' --ssl n', 'NULLBOOLEAN keeps its literal option' );
ok( !eval { CCFE::Subst::field_value( {}, bogus => 1 ); 1 }, 'field_value croaks on an unknown option' );

# ---- lint_template / lint_field -----------------------------------------
sub ids { join ',', map { $_->{id} } CCFE::Subst::lint_template(shift) }
is( ids(q{echo '%{X}'}),            'X', 'lint: %{X} in single quotes' );
is( ids(q{echo "%{X}"}),            'X', '  in double quotes' );
is( ids(q{echo "a %{X} b"}),        'X', '  inside a longer double-quoted string' );
is( ids(q{echo "a" %{X} 'b'}),      '',  '  between two quoted parts is fine' );
is( ids(q{echo %{X}}),              '',  '  unquoted is fine' );
is( ids(q{echo "%r{X}" '%r{Y}'}),   '',  '  %r{} may sit in quotes' );
is( ids(q{echo \"%{X}\"}),          '',  '  an escaped quote does not open a string' );
is( ids(q{echo "$CCFE_FIELD_X" %{Y}}), '', '  a quoted env reference is fine' );
is( ids(q{a '%{P}' "%{Q}" %{R}}),   'P,Q', '  every occurrence is reported' );
like( ( CCFE::Subst::lint_template(q{x '%{X}'}) )[0]{text}, qr/remove the quotes.*%r\{X\}/s,
    '  the message says what to do' );
is_deeply( [ map { $_->{code} } CCFE::Subst::lint_field( { id => 'F', option => q{-c"} } ) ], ['option-quote'], 'lint_field: option ending in a quote' );
is_deeply( [ CCFE::Subst::lint_field( { id => 'F', option => '-c' } ) ], [], '  a plain option is fine' );
is_deeply( [ CCFE::Subst::lint_field( { id => 'F' } ) ], [], '  no option is fine' );


done_testing;
