package CCFE::Subst;

# Pure substitution engine for the %{...} placeholders of a CCFE template.
#
# A form action, a form-to-form call, a list_cmd and a form init command all
# carry `%{ID}` placeholders that stand for field values, `%{ARGVn}` for the
# arguments the form was called with, and `%{*}` for every field at once.  This
# module is the one place that replaces them; ccfe.pl owns reading the field
# buffers and running the result.  Nothing here touches a terminal, a global or
# the real environment.
#
#   substitute($template, \%values, %opts)  -> string
#   substitute_words($template, \%values, %opts) -> list of words
#   field_value(\%field)                    -> string
#   export_env(\%env, \%raw)                -> undef
#
# A template is scanned once: a value is inserted as it is and never searched
# for placeholders itself, so text a user typed (a field value, a form argument)
# cannot name another placeholder.  Ids are looked up literally in the values
# hash; they are never interpolated into a pattern.

use v5.36;
use Carp qw(croak);

our $VERSION = '2.4';

my %KNOWN_OPT = map { $_ => 1 } qw(strip);

# substitute($template, \%values, %opts)
#
# Returns $template with each %{ID} whose ID is a key of %values replaced by
# that value.  An ID with no entry is left exactly as written, unless it
# matches the `strip` option (a qr//), in which case it is removed -- ccfe.pl
# uses that for an %{ARGVn} the caller did not supply.  Unknown options croak,
# so a later option (shell quoting) cannot be silently ignored by an old caller.
sub substitute ( $template, $values, %opts ) {
    for my $k ( keys %opts ) {
        croak "CCFE::Subst: unknown option '$k'" unless $KNOWN_OPT{$k};
    }
    my $strip = $opts{strip};
    return $template unless defined $template;
    $template =~ s!%\{([^}]*)\}!
        my $id = $1;
        exists $values->{$id}                    ? $values->{$id}
      : ( defined $strip and $id =~ $strip )     ? ''
      :                                            "%{$id}"
    !gex;
    return $template;
}

# substitute_words($template, \%values, %opts)
#
# Splits the template on whitespace first, then substitutes each word on its
# own, so a value that contains blanks stays inside the word its placeholder
# was in.  A word that comes out empty is dropped.  Used for a form that calls
# another form: every returned word is one argument.
sub substitute_words ( $template, $values, %opts ) {
    $template //= '';
    $template =~ s/^\s+//;
    return grep { length } map { substitute( $_, $values, %opts ) }
      split /\s+/, $template;
}

# field_value(\%field)
#
# The text %{ID} stands for in an action, from plain field data:
#
#   kind           'plain' (default), 'boolean' or 'nullboolean'
#   value          the field's value
#   option         the field's option attribute (may be undef)
#   changed        true if the user changed the field
#   ignore_unchgd  true to contribute nothing while unchanged
#   yes, no        for boolean kinds: the strings that mean YES and NO
#
# Plain: the trimmed value; with an option, "<opt> <value>" (no blank when the
# option ends in "="), repeated per blank-separated word, or the whole value
# wrapped in the quote character the option ends with.  A leading blank is added
# whenever an option contributes, so "%{A}%{B}" never glues two options.  An
# empty value contributes nothing.  BOOLEAN: the first (YES) or second (NO)
# comma-separated option.  NULLBOOLEAN: "<option> y" or "<option> n".
sub field_value ($f) {
    return '' if ( !$f->{changed} && $f->{ignore_unchgd} );

    my $kind  = $f->{kind}  // 'plain';
    my $value = $f->{value} // '';

    if ( $kind eq 'boolean' ) {
        my ( $yes_opt, $no_opt ) = split /\s*,\s*/, $f->{option} // '', 2;
        return " $yes_opt" if $value eq $f->{yes};
        return " $no_opt"  if defined $no_opt;
        return '';
    }
    if ( $kind eq 'nullboolean' ) {
        return " $f->{option} y" if $value eq $f->{yes};
        return " $f->{option} n" if $value eq $f->{no};
        return '';
    }

    $value =~ s/^\s+//;
    $value =~ s/\s+$//;
    my $option = $f->{option};
    return $value if ( !$option || $value eq '' );

    my $quote = $option =~ s/(['"])$// ? $1 : '';
    my $sep   = $option =~ /=$/        ? '' : ' ';
    my $out;
    if ($quote) {
        $out = "$option$sep$quote$value$quote";
    }
    elsif ( $value =~ /\s/ ) {
        $out = join ' ', map { "$option$sep$_" } split /\s+/, $value;
    }
    else {
        $out = "$option$sep$value";
    }
    return " $out";
}

# export_env(\%env, \%raw)
#
# Makes %env carry the CCFE_FIELD_<ID> variables of exactly the fields in %raw
# (ID => value): every CCFE_FIELD_* already present is removed first, so the
# values of an earlier form never leak into this one.  ccfe.pl passes \%ENV.
sub export_env ( $env, $raw ) {
    delete $env->{$_} for grep { /\ACCFE_FIELD_/ } keys %{$env};
    for my $id ( keys %{$raw} ) {
        next if ( !defined $id || $id eq '' );
        $env->{"CCFE_FIELD_$id"} = $raw->{$id} // '';
    }
    return;
}

1;

__END__

=head1 NAME

CCFE::Subst - pure substitution engine for CCFE's C<%{...}> placeholders

=head1 SYNOPSIS

    use CCFE::Subst;

    my $cmd = CCFE::Subst::substitute( 'ping %{HOST}', { HOST => 'a b' } );

    # form-to-form call: each word stays one argument
    my ( $form, @args ) =
      CCFE::Subst::substitute_words( 'show %{NAME}', { NAME => 'two words' } );

    # the text a field stands for in an action (option, quotes, booleans)
    my $text = CCFE::Subst::field_value(
        { kind => 'plain', value => 'x y', option => '-f', changed => 1 } );
    # ' -f x -f y'

    CCFE::Subst::export_env( \%ENV, { HOST => 'a b' } );

=head1 DESCRIPTION

The one place C<%{ID}> placeholders are replaced, for form actions, form calls,
C<list_cmd> and C<init>. A template is scanned once; inserted values are never
re-scanned, so a value typed by a user cannot expand another placeholder. Ids
are matched as literal text.

=head2 substitute($template, \%values, %opts)

Replaces every C<%{ID}> whose C<ID> is a key of C<%values>. An unknown id is
left as written. Option C<strip> (a C<qr//>) removes unknown ids that match it.
Any other option croaks.

=head2 substitute_words($template, \%values, %opts)

Splits the template on whitespace, substitutes each word, drops words that come
out empty and returns the list.

=head2 field_value(\%field)

Formats one field for an action. Keys: C<kind> (C<plain>, C<boolean>,
C<nullboolean>), C<value>, C<option>, C<changed>, C<ignore_unchgd>, and for the
boolean kinds C<yes> and C<no>.

=head2 export_env(\%env, \%raw)

Removes every C<CCFE_FIELD_*> from C<%env>, then sets one per entry of C<%raw>.

=head1 SEE ALSO

L<ccfe_form(5)>, L<CCFE::Action>.

=cut
