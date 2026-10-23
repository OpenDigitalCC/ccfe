package CCFE::Action;

# Pure parser for a CCFE action string (ROADMAP M7, docs/history/REFACTOR.md §3).
#
# An action string is `VERB[(opt,opt,...)]:ARGS` -- e.g. "run:ls -l",
# "menu:submenu", "system(confirm,wait_key):reboot".  parse() splits it into
# its verb, its option list and its raw argument string, with no terminal and
# no globals.  do_menu()/do_form() in ccfe.pl own the dispatch -- running the
# verb, prompting for `confirm`, honouring `log`/`wait_key` -- which is
# effectful (it draws confirmation lists and spawns commands) and stays there.
# This was the same five-line parse duplicated at both call sites.
#
# parse($str) returns a hashref:
#   { verb => 'run',              # lower-cased; undef if the head is malformed
#     opts => [ 'confirm', ... ], # option names, in order (possibly empty)
#     args => 'ls -l' }           # everything after the first ':', verbatim
#                                 # (undef if the string carried no ':')
#
# The head is leading-whitespace-trimmed before matching (as do_form already
# did, and a no-op for menu actions, which the .menu parser trims).  A head
# that is not `word` or `word(opts)` yields verb => undef, opts => [] -- the
# caller's verb dispatch then simply finds no match, exactly as before.

use v5.36;

our $VERSION = '2.4';

# The action grammar in one table, read by `ccfe -k` (CCFE::Lint).  `where`
# lists the object kinds the verb dispatches in (do_menu and do_form do not
# share every verb), `args` says whether the verb needs an argument after the
# colon, `opts` the options only this verb takes; `confirm` and `log` apply to
# every verb.
our @COMMON_OPTS = qw( confirm log );
our %VERB        = (
    menu   => { where => [qw(menu)],      args => 1, opts => [] },
    form   => { where => [qw(menu form)], args => 1, opts => [] },
    run    => { where => [qw(menu form)], args => 1, opts => ['argv'] },
    system => { where => [qw(menu form)], args => 1, opts => ['wait_key'] },
    exec   => { where => [qw(menu form)], args => 1, opts => [] },
    reload => { where => [qw(menu)],      args => 0, opts => [] },
    theme  => { where => [qw(menu)],      args => 0, opts => [] },
    keymap => { where => [qw(menu)],      args => 0, opts => [] },
    search => { where => [qw(menu)],      args => 0, opts => [] },
);

sub parse ($str) {
    my ( $head, $args ) = split /:/, $str // '', 2;
    $head //= '';
    $head =~ s/^\s+//;
    $head = lc $head;

    my ( $verb, $optstr );
    if ( $head =~ /^([a-zA-Z]+)\(?([a-zA-Z_,]*)\)?$/ ) {
        $verb   = $1;
        $optstr = $2;
    }
    my @opts = defined $optstr ? split( /,\s*/, $optstr ) : ();
    return { verb => $verb, opts => \@opts, args => $args };
}

# lint($str, $where) -> list of problem texts for an action string in a menu
# ($where = 'menu') or a form ($where = 'form'): a head that is not
# VERB[(opts)], an unknown verb, a verb that does not apply in $where, an
# option the verb does not take, a missing argument.  An empty list means the
# action is well formed.  A missing or blank action is the caller's to report.
sub lint ( $str, $where = 'menu' ) {
    my $act = parse($str);
    return (
        qq{malformed action "$str" (expected VERB or VERB(OPTIONS), then a colon and the arguments)}
    ) unless defined $act->{verb};

    my $verb = $act->{verb};
    my $def  = $VERB{$verb}
      or return ( sprintf 'unknown verb "%s" (known: %s)',
        $verb, join( ', ', sort keys %VERB ) );
    return (qq{verb "$verb" does not apply in a $where})
      unless grep { $_ eq $where } @{ $def->{where} };

    my @p;
    my %ok = map { $_ => 1 } @COMMON_OPTS, @{ $def->{opts} };
    for my $opt ( grep { length } @{ $act->{opts} } ) {
        next if $ok{$opt};
        my ($owner) =
          grep {
            grep { $_ eq $opt }
              @{ $VERB{$_}{opts} }
          } sort keys %VERB;
        push @p,
          defined $owner
          ? qq{the $opt option applies to $owner only: $str}
          : sprintf 'unknown option "%s" for verb "%s" (valid: %s)',
          $opt, $verb, join( ', ', sort keys %ok );
    }
    my $has_args = defined $act->{args} && $act->{args} =~ /\S/;
    push @p, qq{verb "$verb" needs an argument after the colon}
      if $def->{args} && !$has_args;
    return @p;
}

1;

__END__

=head1 NAME

CCFE::Action - pure parser for a CCFE action string

=head1 SYNOPSIS

    use CCFE::Action;
    my $act = CCFE::Action::parse('system(confirm,wait_key):reboot');
    # $act = { verb => 'system',
    #          opts => [ 'confirm', 'wait_key' ],
    #          args => 'reboot' }

=head1 DESCRIPTION

An action string is C<< VERB[(opt,opt,...)]:ARGS >> - for example C<run:ls -l>,
C<menu:submenu>, C<system(confirm,wait_key):reboot>. This module splits one into
its verb, option list and raw argument string, with no terminal and no globals.
C<do_menu>/C<do_form> in F<ccfe.pl> own the dispatch - running the verb,
prompting for C<confirm>, honouring C<log>/C<wait_key> - which is effectful and
stays there. The parse was previously duplicated at both call sites.

=head1 FUNCTIONS

=head2 parse

    my $act = CCFE::Action::parse($str);

Returns a hashref:

=over 4

=item C<verb>

The lower-cased verb, or C<undef> if the head is malformed.

=item C<opts>

An arrayref of option names, in order (possibly empty).

=item C<args>

Everything after the first C<:>, verbatim; C<undef> if the string carried no
C<:>.

=back

The head is leading-whitespace-trimmed before matching. A head that is not
C<word> or C<word(opts)> yields C<< verb => undef, opts => [] >>, so the caller's
verb dispatch simply finds no match - exactly the previous behaviour.

=head2 lint

    my @problems = CCFE::Action::lint( $str, 'menu' );   # or 'form'

Checks an action string against the verb table (C<%CCFE::Action::VERB>, the one
place that lists the verbs, where each applies, and the options each takes) and
returns the problem texts, empty when the action is well formed.

=head1 SEE ALSO

L<ccfe_menu(5)>, L<ccfe_form(5)>, F<docs/history/REFACTOR.md> section 3.

=cut
