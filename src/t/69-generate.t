#!/usr/bin/perl
#
# CCFE::Generate: the menu and form text a program writes, and that the
# parsers read back as the same structure (round trip); the refusals that keep
# a value from starting a new line, a new block or a new attribute.
#
# Pure: no install, no pty, no curses.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use Test::More;

require_ok('CCFE::Generate') or BAIL_OUT('cannot load CCFE::Generate');
require CCFE::MenuFile;
require CCFE::FormFile;
require CCFE::Action;

my $SEPARATOR = 256;
my %opt       = (
    bool     => { yes => 1, no => 0 },
    type     => { string => 1, ucstring => 2, numeric => 4, boolean => 8 },
    sep_type => { text => 1, text_center => 2, line => 3, line_double => 4 },
    separator => $SEPARATOR,
    no        => 0,
);

# The loader drops comment lines before the bracket parser sees the text.
sub uncomment {
    my ($text) = @_;
    return join '', grep { !/^\s*#/ } split /^/m, $text;
}

# ---- a menu ----------------------------------------------------------------
my $menu = {
    title => 'Operator menu',
    top   => [ 'Pick an item.', 'Enter runs it.' ],
    items => [
        { id => 'A_ONE', descr => 'First item',  action => 'form:x.d/one' },
        { id => 'TWO',   descr => 'Second item', action => 'run(argv):echo hi', filter => 'json' },
        { id => 'NOACT', descr => 'Item without an action' },
    ],
};
my $text = CCFE::Generate::menu_text($menu);
my ( $m, $st, $warn, $count ) = CCFE::MenuFile::parse( uncomment($text) );
is( $st,    'ok', 'menu text parses' );
is( $count, 3,    '  three items' );
is_deeply( $warn, [], '  no warnings' );
is( $m->{title}, 'Operator menu', '  title' );
is_deeply( $m->{top}, [ 'Pick an item.', 'Enter runs it.' ], '  top lines' );
is_deeply(
    $m->{items},
    [
        { id => 'A_ONE', descr => 'First item',  action => 'form:x.d/one' },
        { id => 'TWO',   descr => 'Second item', action => 'run(argv):echo hi', filter => 'json' },
        { id => 'NOACT', descr => 'Item without an action' },
    ],
    '  items round trip'
);

my $hdr = CCFE::Generate::menu_text( $menu, header => "Generated.\nDo not edit." );
like( $hdr, qr/\A# Generated\.\n# Do not edit\.\n/, 'a header becomes comment lines' );
( $m, $st ) = CCFE::MenuFile::parse( uncomment($hdr) );
is( $st, 'ok', '  and they do not disturb the parse' );

# ---- a form ----------------------------------------------------------------
my $form = {
    title  => 'A form',
    top    => [ 'One line', 'Two lines' ],
    fields => [
        {
            id       => 'HOSTS',
            label    => 'Hosts',
            type     => 'string',
            len      => 40,
            hscroll  => 1,
            required => 1,
            list_cmd => 'const:multi-val:"a-01","b-01"',
        },
        { separator => 'text', text => 'Which hosts to run on', htab => 1 },
        {
            id       => 'A_PORT',
            label    => 'port',
            type     => 'numeric',
            len      => 10,
            option   => '-p',
            default  => 'const:443',
            required => 1,
        },
        {
            id      => 'A_LIST',
            label   => 'list',
            type    => 'boolean',
            option  => '--list',
            default => 'const:NO',
        },
        {
            id            => 'A_NAME',
            label         => 'name',
            type          => 'string',
            ignore_unchgd => 1,
            enabled       => 1,
            hidden        => 0,
            list_sep      => ',',
        },
    ],
    action => { verb => 'run', opts => [ 'argv', 'confirm' ], args => 'prog %{HOSTS} -- %{A_PORT}' },
    filter => 'json',
};
$text = CCFE::Generate::form_text($form);
my ( $f, $fst, $fwarn, $fc ) = CCFE::FormFile::parse( uncomment($text), \%opt );
is( $fst, 'ok', 'form text parses' );
is_deeply( $fwarn, [], '  no warnings' ) or diag $text;
is( $fc,         5,        '  five field and separator blocks' );
is( $f->{title}, 'A form', '  title' );
is_deeply( $f->{top}, [ 'One line', 'Two lines' ], '  top' );
is( $f->{action}, 'run(argv,confirm):prog %{HOSTS} -- %{A_PORT}', '  action' );
is( $f->{filter}, 'json', '  filter' );

my @fl = @{ $f->{fields} };
is( $fl[0]{id},       'HOSTS',                         '  field 1 id' );
is( $fl[0]{type},     1,                               '  type string' );
is( $fl[0]{len},      40,                              '  len' );
is( $fl[0]{hscroll},  1,                               '  hscroll yes' );
is( $fl[0]{required}, 1,                               '  required yes' );
is( $fl[0]{list_cmd}, 'const:multi-val:"a-01","b-01"', '  list_cmd verbatim' );
is( $fl[1]{type},     $SEPARATOR,                      '  separator block' );
is( $fl[1]{sep_type}, 1,                               '    type text' );
is( $fl[1]{label},    'Which hosts to run on',         '    text' );
is( $fl[2]{type},     4,                               '  numeric type' );
is( $fl[2]{option},   '-p',                            '  option' );
is( $fl[2]{default},  'const:443',                     '  default' );
is( $fl[3]{type},     8,                               '  boolean type' );
is( $fl[3]{option},   '--list',                        '  boolean option' );
is( $fl[4]{ignore_unchgd}, 1, '  ignore_unchgd yes' );
is( $fl[4]{hidden},        0, '  hidden no' );
is( $fl[4]{list_sep}, ',', '  list_sep' );
is( $fl[4]{label}, 'name', '  label' );

# an action given as a plain string
$text = CCFE::Generate::form_text(
    {
        title  => 'T',
        fields => [ { id => 'X', label => 'x', type => 'string' } ],
        action => 'run:echo %{X}',
    }
);
( $f, $fst ) = CCFE::FormFile::parse( uncomment($text), \%opt );
is( $f->{action}, 'run:echo %{X}', 'an action may be a plain string' );
ok( !exists $f->{filter}, '  and no filter block is written when none is given' );

# the emitted action's head reads back through the action parser
my $act = CCFE::Action::parse( $form->{action}{verb} . '(' . join( ',', @{ $form->{action}{opts} } ) . '):x' );
is_deeply( $act->{opts}, [ 'argv', 'confirm' ], 'action options keep their order' );

# ---- deterministic -----------------------------------------------------------
is( CCFE::Generate::form_text($form), CCFE::Generate::form_text($form), 'the same data gives the same text' );

# ---- refusals ---------------------------------------------------------------
my @bad = (
    [ 'a newline in a label', sub { CCFE::Generate::form_text( { title => 'T', fields => [ { id => 'X', label => "a\nb" } ], action => 'run:x' } ) } ],
    [ 'a newline in an item description', sub { CCFE::Generate::menu_text( { title => 'T', items => [ { id => 'X', descr => "a\nitem {" } ] } ) } ],
    [ 'an unbalanced brace in a title', sub { CCFE::Generate::menu_text( { title => 'a } b', items => [ { id => 'X', descr => 'd' } ] } ) } ],
    [ 'an unclosed brace in an action', sub { CCFE::Generate::form_text( { title => 'T', fields => [ { id => 'X', label => 'x' } ], action => 'run:echo {' } ) } ],
    [ 'a field id with a space', sub { CCFE::Generate::form_text( { title => 'T', fields => [ { id => 'A B', label => 'x' } ], action => 'run:x' } ) } ],
    [ 'a duplicate field id', sub { CCFE::Generate::form_text( { title => 'T', fields => [ { id => 'A', label => 'x' }, { id => 'A', label => 'y' } ], action => 'run:x' } ) } ],
    [ 'a menu item id with a dot', sub { CCFE::Generate::menu_text( { title => 'T', items => [ { id => 'A.B', descr => 'd' } ] } ) } ],
    [ 'an unknown field type', sub { CCFE::Generate::form_text( { title => 'T', fields => [ { id => 'A', label => 'x', type => 'blob' } ], action => 'run:x' } ) } ],
    [ 'an unknown field key', sub { CCFE::Generate::form_text( { title => 'T', fields => [ { id => 'A', label => 'x', colour => 'red' } ], action => 'run:x' } ) } ],
    [ 'more than two top lines', sub { CCFE::Generate::menu_text( { title => 'T', top => [ 1, 2, 3 ], items => [ { id => 'X', descr => 'd' } ] } ) } ],
    [ 'an action option with a bad character', sub { CCFE::Generate::form_text( { title => 'T', fields => [ { id => 'A', label => 'x' } ], action => { verb => 'run', opts => ['a)b'], args => 'x' } } ) } ],
    [ 'a menu with no items', sub { CCFE::Generate::menu_text( { title => 'T', items => [] } ) } ],
);
for my $b (@bad) {
    my ( $what, $code ) = @{$b};
    ok( !eval { $code->(); 1 }, "refused: $what" );
}

done_testing;
