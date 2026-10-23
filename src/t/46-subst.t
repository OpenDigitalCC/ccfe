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

# ---- unknown options are refused (quote mode arrives in a later change) --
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

done_testing;
