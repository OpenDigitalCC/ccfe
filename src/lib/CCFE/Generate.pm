package CCFE::Generate;

# Pure writer for CCFE `.menu` and `.form` text.
#
# menu_text(\%menu) and form_text(\%form) turn a plain data description into
# the text of a menu or a form, the inverse of CCFE::MenuFile::parse and
# CCFE::FormFile::parse: the emitted text parses back to the same structure.
# Nothing here touches a terminal, a file or a global.
#
# The text is built for a reader that splits on line breaks and balanced
# braces, so a value that could start a new line, close a block early or
# open one is refused (croak) instead of being written: a description taken
# from outside the program must not be able to add an item, a field or an
# action to the file it appears in.

use v5.36;
use Carp qw(croak);

our $VERSION = '2.4';

my $ID_RE = qr/\A[A-Za-z0-9_-]+\z/;

my %TYPE =
  map { $_ => 1 } qw( string ucstring numeric integer boolean nullboolean );
my %SEP_TYPE =
  map { $_ => 1 } qw( text text_center line line_double );

# Field keys, in the order they are written.  A boolean key is written YES or
# NO; every other value is written as it is.
my @FIELD_KEYS = qw(
  id label type len hscroll htab vtab enabled hidden required persist
  ignore_unchgd option default list_cmd list_sep
);
my %BOOL_KEY =
  map { $_ => 1 } qw( hscroll enabled hidden required persist ignore_unchgd );
my %FIELD_KEY = map { $_ => 1 } @FIELD_KEYS;

my %ITEM_KEY = map { $_ => 1 } qw( id descr action filter );

# --- value checks -----------------------------------------------------------

# One line of text: no line break or other control character, braces balanced,
# surrounding blanks dropped (the parsers drop them too).
sub _line ( $what, $value ) {
    croak "$what: no value" unless defined $value;
    ( my $v = "$value" ) =~ s/\A\s+|\s+\z//g;
    croak "$what: a line break or control character in \"$value\""
      if $v =~ /[[:cntrl:]]/;
    my $depth = 0;
    for my $c ( split //, $v ) {
        $depth++                                       if $c eq '{';
        $depth--                                       if $c eq '}';
        croak "$what: unbalanced braces in \"$value\"" if $depth < 0;
    }
    croak "$what: unbalanced braces in \"$value\"" if $depth;
    return $v;
}

sub _id ( $what, $value ) {
    croak "$what: no id" unless defined $value && length $value;
    croak "$what: bad id \"$value\" (letters, digits, - and _)"
      unless $value =~ $ID_RE;
    return $value;
}

sub _comments ($header) {
    return '' unless defined $header && length $header;
    return join( '', map { length $_ ? "# $_\n" : "#\n" } split /\n/, $header );
}

# top { } holds at most two lines
sub _top ( $what, $lines ) {
    return '' unless $lines && @{$lines};
    croak "$what: top holds at most two lines" if @{$lines} > 2;
    my @l = map { _line( "$what top", $_ ) } @{$lines};
    return "top {\n" . join( '', map { "  $_\n" } @l ) . "}\n";
}

# --- menus -------------------------------------------------------------------

sub menu_text ( $menu, %opt ) {
    croak 'menu_text: a menu is a hash' unless ref $menu eq 'HASH';
    my $items = $menu->{items};
    croak 'menu: no items' unless $items && @{$items};

    my $out = _comments( $opt{header} );
    $out .= 'title { ' . _line( 'menu title', $menu->{title} ) . " }\n"
      if defined $menu->{title};
    $out .= _top( 'menu', $menu->{top} );
    $out .= 'path { ' . _line( 'menu path', $menu->{path} ) . " }\n"
      if defined $menu->{path};

    my %seen;
    for my $it ( @{$items} ) {
        croak 'menu item: a hash is expected' unless ref $it eq 'HASH';
        for my $k ( keys %{$it} ) {
            croak "menu item: unknown key \"$k\"" unless $ITEM_KEY{$k};
        }
        my $id = _id( 'menu item', $it->{id} );
        croak "menu item: duplicate id \"$id\"" if $seen{$id}++;
        $out .= "item {\n  id = $id\n";
        for my $k (qw( descr action filter )) {
            next unless defined $it->{$k};
            $out .= "  $k = " . _line( "menu item $id $k", $it->{$k} ) . "\n";
        }
        $out .= "}\n";
    }
    return $out;
}

# --- forms -------------------------------------------------------------------

# The action: a string, or { verb, opts => [..], args }.
sub _action ($action) {
    return _line( 'form action', $action ) unless ref $action;
    croak 'form action: a string or a hash is expected'
      unless ref $action eq 'HASH';
    my $verb = $action->{verb};
    croak 'form action: no verb'            unless defined $verb;
    croak "form action: bad verb \"$verb\"" unless $verb =~ /\A[a-z]+\z/;
    my @opts = @{ $action->{opts} // [] };
    for my $o (@opts) {
        croak "form action: bad option \"$o\"" unless $o =~ /\A[a-z_]+\z/;
    }
    my $head = $verb . ( @opts ? '(' . join( ',', @opts ) . ')' : '' );
    return _line( 'form action', "$head:" . ( $action->{args} // '' ) );
}

# The text of one field attribute.
sub _field_value ( $id, $k, $value ) {
    return $value ? 'YES' : 'NO' if $BOOL_KEY{$k};
    return $id                   if $k eq 'id';
    if ( $k eq 'type' ) {
        my $t = lc $value;
        croak "field $id: unknown type \"$value\"" unless $TYPE{$t};
        return uc $t;
    }
    if ( $k eq 'list_sep' ) {
        croak "field $id: list_sep is one of blank , ; :"
          unless $value =~ /\A[ ,;:]\z/;
        return qq{"$value"};
    }
    if ( $k =~ /\A(?:len|htab|vtab)\z/ ) {
        croak "field $id: $k is a whole number" unless $value =~ /\A[0-9]+\z/;
        return $value;
    }
    return _line( "field $id $k", $value );
}

sub _field_block ( $f, $seen ) {
    for my $k ( keys %{$f} ) {
        croak "field: unknown key \"$k\"" unless $FIELD_KEY{$k};
    }
    my $id = _id( 'field', $f->{id} );
    croak "field: duplicate id \"$id\"" if $seen->{$id}++;
    my $out = "field {\n";
    for my $k (@FIELD_KEYS) {
        next unless defined $f->{$k};
        $out .= "  $k = " . _field_value( $id, $k, $f->{$k} ) . "\n";
    }
    return $out . "}\n";
}

sub _separator_block ($s) {
    my $type = lc( $s->{separator} );
    $type = 'text' if $type eq '1';
    croak "separator: unknown type \"$s->{separator}\"" unless $SEP_TYPE{$type};
    for my $k ( keys %{$s} ) {
        croak "separator: unknown key \"$k\""
          unless $k =~ /\A(?:separator|text|htab|vtab)\z/;
    }
    my $out = "separator {\n  type = " . uc($type) . "\n";
    $out .= '  text = ' . _line( 'separator text', $s->{text} ) . "\n"
      if defined $s->{text};
    for my $k (qw( htab vtab )) {
        next                                    unless defined $s->{$k};
        croak "separator: $k is a whole number" unless $s->{$k} =~ /\A[0-9]+\z/;
        $out .= "  $k = $s->{$k}\n";
    }
    return $out . "}\n";
}

sub form_text ( $form, %opt ) {
    croak 'form_text: a form is a hash' unless ref $form eq 'HASH';
    my $fields = $form->{fields};
    croak 'form: no fields' unless $fields && @{$fields};

    my $out = _comments( $opt{header} );
    $out .= 'title { ' . _line( 'form title', $form->{title} ) . " }\n"
      if defined $form->{title};
    $out .= _top( 'form', $form->{top} );
    $out .= 'path { ' . _line( 'form path', $form->{path} ) . " }\n"
      if defined $form->{path};

    my %seen;
    for my $f ( @{$fields} ) {
        croak 'form field: a hash is expected' unless ref $f eq 'HASH';
        $out .=
          defined $f->{separator}
          ? _separator_block($f)
          : _field_block( $f, \%seen );
    }
    $out .= 'action { ' . _action( $form->{action} ) . " }\n"
      if defined $form->{action};
    $out .= 'filter { ' . _line( 'form filter', $form->{filter} ) . " }\n"
      if defined $form->{filter};
    return $out;
}

1;

__END__

=head1 NAME

CCFE::Generate - pure writer for CCFE F<.menu> and F<.form> text

=head1 SYNOPSIS

    use CCFE::Generate;

    my $menu = CCFE::Generate::menu_text( {
        title => 'Operator menu',
        top   => [ 'Pick an item.' ],
        items => [
            { id => 'DISK', descr => 'Disk usage', action => 'run:df -h' },
            { id => 'HOST', descr => 'Ping a host', action => 'form:ping' },
        ],
    } );

    my $form = CCFE::Generate::form_text( {
        title  => 'Ping',
        fields => [
            { id => 'HOST', label => 'Host', type => 'string', len => 30,
              required => 1 },
        ],
        action => { verb => 'run', opts => ['argv'], args => 'ping -c1 %{HOST}' },
        filter => 'json',
    }, header => 'Generated: do not edit.' );

=head1 DESCRIPTION

Builds the text of a menu or a form from a plain data description. The text
parses back through L<CCFE::MenuFile> and L<CCFE::FormFile> to the same
structure. There is no terminal, file or global state.

The parsers read a line at a time and balance braces, so a value that holds a
line break or other control character, or braces that do not balance, would
start a new item, close a block or open one. Such a value is refused with
C<croak>; so are an id outside letters, digits, C<-> and C<_>, a duplicate id,
an unknown key and an unknown field type.

=head1 FUNCTIONS

=head2 menu_text

    my $text = CCFE::Generate::menu_text( \%menu, header => $comment );

C<%menu> holds C<title>, C<top> (at most two lines), C<path> and C<items>, a
list of hashes with C<id>, C<descr>, C<action> and C<filter>. At least one item
is required. The optional C<header> becomes comment lines at the top.

=head2 form_text

    my $text = CCFE::Generate::form_text( \%form, header => $comment );

C<%form> holds C<title>, C<top>, C<path>, C<fields>, C<action> and C<filter>.

The C<action> is a string (C<run:ls>) or a hash C<< { verb, opts, args } >>
that is written C<verb(opt,opt):args>.

Each entry of C<fields> is a field hash with the keys C<id label type len
hscroll htab vtab enabled hidden required persist ignore_unchgd option default
list_cmd list_sep>, or a separator hash with C<separator> (C<text>,
C<text_center>, C<line> or C<line_double>), C<text>, C<htab> and C<vtab>. The
boolean keys are written C<YES> or C<NO>; C<type> is C<string>, C<ucstring>,
C<numeric>, C<integer>, C<boolean> or C<nullboolean>; C<list_sep> is one of blank, C<,>,
C<;> and C<:>.

=head1 SEE ALSO

L<CCFE::MenuFile>, L<CCFE::FormFile>, L<CCFE::Generate::CtrlExec>,
L<ccfe_menu(5)>, L<ccfe_form(5)>.

=cut
