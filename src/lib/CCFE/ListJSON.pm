package CCFE::ListJSON;

# Pure support for the `json(...)` list_cmd source: the head parser and the
# JSON-to-list-entries conversion.  Nothing here runs a command or touches a
# terminal; ccfe.pl runs the command exactly as for a `command:` source and
# hands the output lines to entries().
#
#   list_cmd = json(value=KEY,descr=KEY,path=a.b):[LIST-TYPE:]COMMAND
#
#   parse_head($list_cmd) -> ( \%spec, undef ) | ( undef, $error )
#       %spec = { value, descr, path, type, command }
#       LIST-TYPE is single-val (the default) or multi-val.
#   entries($json_text, \%spec) -> ( \@lines, undef ) | ( undef, $error )
#       one list line per array element, in the "VALUE DESCRIPTION" form the
#       value chooser splits (see split_entry).
#   split_entry($line) -> ( $value, $descr )
#       what the value chooser does with a list line: the value ends at the
#       first blank that is not escaped.  In the value, "\ " is a blank and
#       "\\" is a backslash; any other backslash is itself.  entries() writes
#       a value so that any text comes back unchanged.

use v5.36;
use JSON::PP ();

our $VERSION = '3.0';

my %KNOWN_OPT = map { $_ => 1 } qw(value descr path);

# True when a list_cmd string names the json source.
sub is_json ($list_cmd) {
    return ( $list_cmd // '' ) =~ /\A\s*json\s*\(/i ? 1 : 0;
}

sub parse_head ($list_cmd) {
    $list_cmd //= '';
    $list_cmd =~ /\A\s*json\s*\(([^()]*)\)\s*:(.*)\z/is
      or return ( undef, 'json source: expected json(value=KEY,...):COMMAND' );
    my ( $opts, $rest ) = ( $1, $2 );

    my %spec = ( type => 'single-val' );
    for my $o ( split /,/, $opts, -1 ) {
        $o =~ s/\A\s+|\s+\z//g;
        next if $o eq '' && $opts =~ /\A\s*\z/;
        my ( $k, $v ) = split /\s*=\s*/, $o, 2;
        $k = lc( $k // '' );
        return ( undef, "json source: unknown option \"$k\"" )
          unless $KNOWN_OPT{$k};
        return ( undef, "json source: option \"$k\" has no value" )
          if !defined $v || $v eq '';
        return ( undef, "json source: option \"$k\" given twice" )
          if exists $spec{$k};
        $spec{$k} = $v;
    }
    return ( undef, 'json source: the value=KEY option is required' )
      unless defined $spec{value};
    if ( defined $spec{path} ) {
        return ( undef, 'json source: path has an empty element' )
          if grep { $_ eq '' } split /\./, $spec{path}, -1;
    }

    if ( $rest =~ /\A\s*(single-val|multi-val)\s*:(.*)\z/is ) {
        $spec{type} = lc $1;
        $rest = $2;
    }
    $rest =~ s/\A\s+//;
    return ( undef, 'json source: no command after the head' )
      if $rest =~ /\A\s*\z/;
    $spec{command} = $rest;
    return ( \%spec, undef );
}

sub entries ( $text, $spec ) {
    my $data =
      eval { JSON::PP->new->utf8->allow_nonref->decode( $text // '' ) };
    if ( !defined $data && $@ ) {
        my $e = $@;
        $e =~ s/ at \S+ line \d+.*//s;
        $e =~ s/\s+\z//;
        return ( undef, "json source: invalid JSON ($e)" );
    }

    my $err;
    ( $data, $err ) = _walk( $data, $spec->{path} );
    return ( undef, $err ) if defined $err;

    my @lines;
    my $n = 0;
    for my $el (@$data) {
        $n++;
        my ( $line, $e ) = _element( $el, $n, $spec );
        return ( undef, $e ) if defined $e;
        push @lines, $line;
    }
    return ( \@lines, undef );
}

# The array at the dotted $path (the top level when none), or an error.
sub _walk ( $data, $path ) {
    if ( defined $path ) {
        my @seen;
        for my $key ( split /\./, $path ) {
            push @seen, $key;
            return ( undef,
                'json source: path "' . join( '.', @seen ) . '" not found' )
              if ref $data ne 'HASH' || !exists $data->{$key};
            $data = $data->{$key};
        }
    }
    return ( undef,
            'json source: '
          . ( defined $path ? "\"$path\"" : 'the top level' )
          . ' is not an array' )
      if ref $data ne 'ARRAY';
    return ( $data, undef );
}

# One array element as ( $line ) or ( undef, $error ).
sub _element ( $el, $n, $spec ) {
    my ( $value, $descr );
    if ( ref $el eq 'HASH' ) {
        my $key = $spec->{value};
        my $v   = $el->{$key};
        return ( undef, "json source: element $n has no \"$key\" key" )
          if !defined $v;
        return ( undef, "json source: element $n \"$key\" is not a scalar" )
          if ref $v && !JSON::PP::is_bool($v);
        $value = _text($v);
        if ( defined $spec->{descr} ) {
            my $d = $el->{ $spec->{descr} };
            $descr = _text($d) if defined $d && _is_scalar($d);
        }
    }
    elsif ( _is_scalar($el) ) {
        return ( undef, "json source: element $n is null" ) if !defined $el;
        $value = _text($el);
    }
    else {
        return ( undef,
            "json source: element $n is neither an object nor a scalar" );
    }
    return ( _line( $value, $descr ), undef );
}

sub _is_scalar ($v) {
    return !ref $v || JSON::PP::is_bool($v);
}

# A scalar as the bytes ccfe handles everywhere (UTF-8), booleans spelled.
sub _text ($v) {
    return $v ? 'true' : 'false' if JSON::PP::is_bool($v);
    utf8::encode( my $s = "$v" );
    return $s;
}

# The value and the description of a chooser line (see the header).  The
# description is undef when the line has none.
sub split_entry ($line) {
    my $name = '';
    my $n    = length $line;
    my $i    = 0;
    while ( $i < $n ) {
        my $c    = substr $line, $i, 1;
        my $next = $i + 1 < $n ? substr( $line, $i + 1, 1 ) : '';
        if ( $c eq '\\' && ( $next eq '\\' || $next eq ' ' ) ) {
            $name .= $next;
            $i += 2;
        }
        elsif ( $c eq ' ' ) {
            return ( $name, substr( $line, $i + 1 ) );
        }
        else {
            $name .= $c;
            $i++;
        }
    }
    return ( $name, undef );
}

# VALUE [DESCR] as one chooser line: backslashes and blanks in VALUE are
# escaped (see split_entry), line breaks anywhere become blanks so an entry
# stays one line.
sub _line ( $value, $descr ) {
    $value =~ s/[\r\n]+/ /g;
    $value =~ s/\\/\\\\/g;
    $value =~ s/ /\\ /g;
    return $value if !defined $descr || $descr eq '';
    $descr =~ s/[\r\n]+/ /g;
    return "$value $descr";
}

1;

__END__

=head1 NAME

CCFE::ListJSON - the C<json(...)> list_cmd source

=cut
