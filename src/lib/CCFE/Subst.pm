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
#   field_value(\%field, %opts)             -> string
#   shell_quote($text)                      -> one shell word
#   lint_template($template)                -> list of problems
#   lint_field(\%field)                     -> list of problems
#   export_env(\%env, \%raw)                -> undef
#
# A template is scanned once: a value is inserted as it is and never searched
# for placeholders itself, so text a user typed (a field value, a form argument)
# cannot name another placeholder.  Ids are looked up literally in the values
# hash; they are never interpolated into a pattern.

use v5.36;
use Carp qw(croak);

our $VERSION = '3.0';

my %KNOWN_OPT = map { $_ => 1 } qw(strip raw);

# shell_quote($text)
#
# $text as ONE word for /bin/sh: inside single quotes, with an embedded single
# quote written '\''.  An empty text is ''.  The result is also one word for
# Text::ParseWords::shellwords (restricted mode), which yields $text again.
sub shell_quote ($text) {
    $text //= '';
    $text =~ s/'/'\\''/g;
    return "'$text'";
}

# substitute($template, \%values, %opts)
#
# Returns $template with each %{ID} whose ID is a key of %values replaced by
# that value, and each %r{ID} replaced by the entry of the `raw` option (a hash
# ref ID => text; an id missing there falls back to %values).  The caller puts
# the text it wants inserted into the hashes: shell-quoted for %{ID}, as it is
# for %r{ID}.  An ID with no entry is left exactly as written, unless it
# matches the `strip` option (a qr//), in which case it is removed -- ccfe.pl
# uses that for an %{ARGVn} the caller did not supply.  Unknown options croak.
sub substitute ( $template, $values, %opts ) {
    for my $k ( keys %opts ) {
        croak "CCFE::Subst: unknown option '$k'" unless $KNOWN_OPT{$k};
    }
    my $strip = $opts{strip};
    my $raw   = $opts{raw} // $values;
    return $template unless defined $template;
    $template =~ s!%(r?)\{([^}]*)\}!
        my ( $r, $id ) = ( $1, $2 );
        my $src = $r ? $raw : $values;
        exists $src->{$id}                       ? $src->{$id}
      : ( defined $strip and $id =~ $strip )     ? ''
      : $r                                       ? "%r{$id}"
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
sub field_value ( $f, %opts ) {
    for my $k ( keys %opts ) {
        croak "CCFE::Subst: unknown option '$k'" unless $k eq 'quote';
    }
    return _field_value_quoted($f) if $opts{quote};
    return ''                      if ( !$f->{changed} && $f->{ignore_unchgd} );

    my $kind  = $f->{kind}  // 'plain';
    my $value = $f->{value} // '';

    if ( $kind eq 'boolean' ) {
        my ( $yes_opt, $no_opt ) = split /\s*,\s*/, $f->{option} // '', 2;
        return ( defined $yes_opt ? " $yes_opt" : '' ) if $value eq $f->{yes};
        return " $no_opt"                              if defined $no_opt;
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

# The quoted form of field_value: what %{ID} stands for by default.  Option text
# is the author's and stays literal; only the value is quoted, as one word
# (`-x 'v'`, `--name='v'`).  A field carrying `multi` (the separator of a
# multi-value list; blank means whitespace) is split on it and gives one quoted
# word per value, the option repeated per value.  A trailing quote character on
# an option is a pre-3.0 device for quoting the value; it is dropped here (the
# value is quoted anyway) and lint_field reports it.  A plain value with no
# option is the quoted value, '' when empty; an option with no value gives
# nothing.
sub _field_value_quoted ($f) {
    return '' if ( !$f->{changed} && $f->{ignore_unchgd} );

    my $kind = $f->{kind} // 'plain';
    if ( $kind eq 'boolean' || $kind eq 'nullboolean' ) {
        return field_value($f);
    }

    my $value = $f->{value} // '';
    $value =~ s/^\s+//;
    $value =~ s/\s+$//;
    my $option = $f->{option};
    my @words  = ($value);
    if ( defined $f->{multi} ) {
        my $sep = $f->{multi};
        my $re  = $sep =~ /\S/ ? qr/\s*\Q$sep\E\s*/ : qr/\s+/;
        @words = grep { length } split $re, $value;
    }

    if ( !$option ) {
        return join ' ', map { shell_quote($_) } @words;
    }
    return '' if ( $value eq '' || !@words );
    $option =~ s/['"]$//;
    my $sep = $option =~ /=$/ ? '' : ' ';
    return ' ' . join ' ', map { $option . $sep . shell_quote($_) } @words;
}

# The shell quote state after the character $c, outside a single-quoted string.
sub _quote_state ( $state, $c ) {
    return "'"                      if $c eq "'" and $state eq '';
    return $state eq '"' ? '' : '"' if $c eq '"';
    return $state;
}

# lint_template($template)
#
# Problems a pre-3.0 template has under quoted substitution: a %{ID} that sits
# inside shell quotes would be quoted twice.  Returns a list of hashes
# { code => 'in-quotes', id => ID, text => message }.  %r{ID} is never
# reported: raw is asked for on purpose.  The quote state is tracked the way
# /bin/sh reads it (single quotes, double quotes, backslash), so a placeholder
# between two quoted parts is not reported.
sub lint_template ($template) {
    return () unless defined $template;
    my @problems;
    my $state = '';                 # '', "'" or '"'
    my $pos   = 0;
    my $len   = length $template;
    while ( $pos < $len ) {
        my $c = substr $template, $pos, 1;
        if ( $state ne '' and substr( $template, $pos ) =~ /\A%\{([^}]*)\}/ ) {
            my $id = $1;
            push @problems,
              {
                code => 'in-quotes',
                id   => $id,
                text => "%{$id} is inside shell quotes: remove the quotes, "
                  . "%{$id} is quoted automatically (use %r{$id} for raw "
                  . "substitution)",
              };
            $pos += length($id) + 3;
            next;
        }
        if ( $state eq "'" ) {
            $state = '' if $c eq "'";
        }
        elsif ( $c eq '\\' ) {
            $pos++;
        }
        else {
            $state = _quote_state( $state, $c );
        }
        $pos++;
    }
    return @problems;
}

# lint_field(\%field)
#
# Problems a pre-3.0 field has under quoted substitution: an `option` that ends
# in a quote character.  Same result shape as lint_template.
sub lint_field ($f) {
    my $opt = $f->{option};
    return () unless defined $opt and $opt =~ /['"]\s*$/;
    my $id = $f->{id} // '?';
    return (
        {
            code => 'option-quote',
            id   => $id,
            text => "field $id: option ends in a quote character; remove it, "
              . "the value is quoted automatically (use %r{$id} for raw)",
        }
    );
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
Option C<raw> (a hash ref) supplies the text for C<%r{ID}>; an id missing there
is taken from C<%values>. Any other option croaks. The caller puts into the
hashes the text to insert: shell-quoted for C<%{ID}> (see C<field_value> and
C<shell_quote>), as it is for C<%r{ID}>.

=head2 substitute_words($template, \%values, %opts)

Splits the template on whitespace, substitutes each word, drops words that come
out empty and returns the list.

=head2 field_value(\%field)

Formats one field for an action. Keys: C<kind> (C<plain>, C<boolean>,
C<nullboolean>), C<value>, C<option>, C<changed>, C<ignore_unchgd>, and for the
boolean kinds C<yes> and C<no>. With option C<< quote => 1 >> the value is
shell-quoted (see C<shell_quote>); option text stays literal, and a key C<multi>
(the separator of a multi-value list) gives one quoted word per value.

=head2 shell_quote($text)

C<$text> as one /bin/sh word: single-quoted, an embedded C<'> written C<'\''>.
An empty text gives C<''>. Text::ParseWords::shellwords reads the result back as
C<$text>.

=head2 lint_template($template)

Returns one hash per C<%{ID}> that sits inside shell quotes (C<code>
C<in-quotes>, C<id>, C<text>). C<%r{ID}> is never reported.

=head2 lint_field(\%field)

Returns a problem (C<code> C<option-quote>) for a field whose C<option> ends in
a quote character.

=head2 export_env(\%env, \%raw)

Removes every C<CCFE_FIELD_*> from C<%env>, then sets one per entry of C<%raw>.

=head1 SEE ALSO

L<ccfe_form(5)>, L<CCFE::Action>.

=cut
