package CCFE::Messages;

# CCFE message-file reader -- the pure parser for msg/<lang>/<name>.
#
# A message file is data: one `ID = "text"` assignment per line (an indexed
# ID such as `ERR_LITTLE_SCREEN[1]` fills one element of a multi-line
# message).  Blank lines and `#` comments are ignored.  The text is a double-
# quoted string in which only the escapes \\ \" \n \t have a meaning; `$`, `@`
# and everything else are plain characters.  Nothing in the file is ever
# evaluated as Perl, so a message directory cannot run code.

use v5.36;

our $VERSION = '1.60';

# ID = "text" [# comment]: the text is non-quote, non-backslash characters or
# a backslash plus any character.
my $ID     = qr{ ([A-Za-z_]\w* (?: \[\d+\] )?) }x;
my $TEXT   = qr{ ( (?: [^"\\] | \\. )* ) }x;
my $ASSIGN = qr{ \A \s* $ID \s* = \s* " $TEXT " \s* (?: \# .* )? \z }x;

# Parse the lines of a message file.  $known is an arrayref of the IDs the
# program accepts (as written in the file, upper-cased, indices included).
# Returns ( \%value, \@unknown, \@bad ):
#   %value    ID => text, for every accepted assignment (a later one wins)
#   @unknown  IDs that are well-formed but not in $known
#   @bad      the text of lines that are not an assignment
sub parse_lines ( $lines, $known ) {
    my %known = map { $_ => 1 } @{ $known // [] };
    my ( %value, @unknown, @bad );
    for my $raw ( @{ $lines // [] } ) {
        my $line = $raw;
        $line =~ s/\r?\n\z//;
        next if $line =~ /^\s*(?:#.*)?$/;
        if ( $line =~ $ASSIGN ) {
            my ( $id, $text ) = ( uc $1, $2 );
            $text =~ s{\\(.)}{ _unescape($1) }gse;
            if ( $known{$id} ) { $value{$id} = $text }
            else               { push @unknown, $id }
        }
        else {
            push @bad, $line;
        }
    }
    return ( \%value, \@unknown, \@bad );
}

sub _unescape ($c) {
    return "\n" if $c eq 'n';
    return "\t" if $c eq 't';
    return $c;    # \\ \" and any other escaped character: the character
}

# Read and parse a message file; the same return as parse_lines().  Dies
# if the file cannot be opened.
sub parse_file ( $path, $known ) {
    open( my $fh, '<', $path ) or die "cannot open $path: $!\n";
    my @lines = <$fh>;
    close $fh;
    return parse_lines( \@lines, $known );
}

1;

__END__

=head1 NAME

CCFE::Messages - parse a CCFE message file as data

=head1 SYNOPSIS

    my ( $value, $unknown, $bad ) = CCFE::Messages::parse_file( $path, \@ids );

=head1 DESCRIPTION

A message file holds C<ID = "text"> lines. The parser reads them as data and
never evaluates anything, so a message file (for example one found through a
user-influenced directory) cannot run code. Inside the quotes only C<\\>,
C<\"> C<\n> and C<\t> are escapes.

=head2 parse_lines

    my ( $value, $unknown, $bad ) = CCFE::Messages::parse_lines( \@lines, \@ids );

C<$value> maps each accepted upper-cased ID (indices included) to its text;
C<$unknown> lists well-formed IDs not in C<@ids>; C<$bad> lists lines that are
not an assignment.

=head2 parse_file

    my ( $value, $unknown, $bad ) = CCFE::Messages::parse_file( $path, \@ids );

As C<parse_lines>, reading C<$path>; dies when it cannot be opened.

=cut
