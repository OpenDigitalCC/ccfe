package CCFE::Restrict;

# CCFE restricted-mode security policy -- the pure "functional core" for
# deciding what a constrained menu user may do.  Every decision is a pure
# function of its arguments (no package globals, no terminal, no I/O), so it
# is unit-testable without loading the curses program; ccfe.pl wraps these in
# thin helpers that add tracing and pass in its configuration.
#
# New CCFE modules target modern Perl: `use v5.36` turns on strict, warnings
# and subroutine signatures, so the legacy un-strict main program does not
# constrain the style of freshly written code.
#
# See REFACTOR.md section 2 ("preventing escape from the menu").

use v5.36;
use File::Basename   qw(basename);
use Text::ParseWords qw(shellwords);

our $VERSION = '1.60';

# True if the interactive shell escape (F7) must be refused.
sub denies_shell ($restricted) {
    return $restricted ? 1 : 0;
}

# The system directories a restricted session may run programs from.  Mirrors
# ccfe.pl's $MAIN_PATH; callers pass their own list to override.
our $DEFAULT_PATH = '/usr/bin:/bin:/usr/local/bin:/sbin:/usr/sbin';

# Split a command string into argv words.  This is the one parser used both to
# decide and to execute under restriction, so the program that was checked is
# the program that runs.  Input Text::ParseWords considers unbalanced yields
# an empty list, which every caller treats as "refuse".
sub parse_argv ( $cmd = '' ) {
    my @argv = shellwords( $cmd // '' );
    return grep { defined } @argv;
}

# Drop the entries of a colon-separated PATH a restricted session must not
# search: empty and relative entries (".") and anything at or under $home
# (user-writable).  Returns the filtered PATH, de-duplicated, order kept.
sub safe_path ( $path, $home = undef ) {
    my ( %seen, @keep );
    $home = undef     if defined $home and ( $home eq '' or $home eq '/' );
    $home =~ s{/+$}{} if defined $home;
    for my $dir ( split /:/, ( $path // '' ), -1 ) {
        next unless $dir =~ m{^/};
        next
          if defined $home
          and ( $dir eq $home or index( $dir, "$home/" ) == 0 );
        next if $seen{$dir}++;
        push @keep, $dir;
    }
    return join ':', @keep;
}

# True if $dir is owned by root and not writable by group or others, i.e. only
# the administrator decides what a bare allowlist name finds there.
sub dir_trusted ($dir) {
    my @st = stat $dir;
    return 0 unless @st;
    return 0 if $st[4] != 0;
    return 0 if $st[2] & oct(2);
    return 1;
}

# Decide what a restricted system:/exec: command may run.  Returns a hashref
#
#   { why => 'ok' | 'empty' | 'denied' | 'notfound', abs => PATH, argv => [..] }
#
# 'ok' carries the absolute program path to exec and the argv (argv[0] as
# typed).  The first word is resolved against $path only; a word containing a
# slash is allowed solely when it is an absolute allowlist entry, exactly.
# Allowlist entries are bare names (matched only against programs found in a
# root-owned, not world-writable directory of $path) or absolute paths
# (matched exactly).  'notfound' means the command is allowlisted but absent.
sub resolve ( $allow, $args, $path = $DEFAULT_PATH ) {
    my @argv = parse_argv($args);
    return { why => 'empty', argv => [] } unless @argv;

    my $word = $argv[0];
    my @list = grep { defined and length } @{ $allow // [] };
    my @abs  = grep { m{^/} } @list;
    my %bare = map  { $_ => 1 } grep { !m{/} } @list;
    my $deny = { why => 'denied', argv => \@argv };

    if ( $word =~ m{/} ) {
        return $deny unless grep { $_ eq $word } @abs;
        return { why => 'notfound', argv => \@argv }
          unless -f $word and -x _;
        return { why => 'ok', abs => $word, argv => \@argv };
    }

    return $deny if $word eq '.' or $word eq '..';
    return $deny
      unless $bare{$word}
      or grep { basename($_) eq $word } @abs;

    for my $dir ( split /:/, ( $path // '' ), -1 ) {
        next unless $dir =~ m{^/};
        my $cand = "$dir/$word";
        next unless -f $cand and -x _;
        return { why => 'ok', abs => $cand, argv => \@argv }
          if grep { $_ eq $cand } @abs;
        return { why => 'ok', abs => $cand, argv => \@argv }
          if $bare{$word} and dir_trusted($dir);
        return $deny; # first match is where it would run, and it is not trusted
    }
    return { why => 'notfound', argv => \@argv };
}

# True if a verb must be refused.  Only system:/exec: are gated -- they hand
# over the terminal or replace the process, the main escape risk (e.g. an
# editor's ":!sh").  They are allowed only when resolve() accepts the command.
# A command that is allowlisted but not installed is not denied here (the
# caller reports "not found").  run:/menu:/form: are never gated here.
#
#   $allow is an arrayref of permitted names / absolute paths (may be undef).
#   $path  is the restricted PATH the program is resolved against.
sub denies_verb ( $restricted, $allow, $verb, $args, $path = $DEFAULT_PATH ) {
    return 0 unless $restricted;
    return 0 unless defined $verb and ( $verb eq 'system' or $verb eq 'exec' );

    my $why = resolve( $allow, $args, $path )->{why};
    return ( $why eq 'ok' or $why eq 'notfound' ) ? 0 : 1;
}

# Reduce the blast radius of every command CCFE runs: give children a sane
# IFS and strip loader / shell-init hijack variables.  When $restricted is
# true also set LESSSECURE=1 (disables a pager's shell escape) and pin SHELL,
# EDITOR, VISUAL and PAGER to values that cannot start a shell.  Mutates the
# passed environment hashref (defaults to %ENV).
sub harden_env ( $env = \%ENV, $restricted = 0 ) {
    $env->{IFS} = " \t\n";
    delete @{$env}{qw( BASH_ENV ENV CDPATH )};
    delete $env->{$_} for grep { /^LD_/ } keys %$env;
    if ($restricted) {
        $env->{LESSSECURE} = 1;
        $env->{SHELL}      = '/bin/false';
        $env->{EDITOR}     = '/bin/false';
        $env->{VISUAL}     = '/bin/false';
        $env->{PAGER}      = 'cat';
    }
    return;
}

# POSIX-sh single-quote a value so it becomes one literal shell word, immune
# to metacharacters.  Provided for menu authors / future argv-based execution
# that needs to template an untrusted value into a command string safely.
sub sh_quote ( $s = '' ) {
    $s //= '';
    $s =~ s/'/'\\''/g;
    return "'$s'";
}

1;

__END__

=head1 NAME

CCFE::Restrict - restricted-mode security policy (pure functional core)

=head1 SYNOPSIS

    use CCFE::Restrict;

    next if CCFE::Restrict::denies_shell($restricted);
    if ( CCFE::Restrict::denies_verb($restricted, $allow, 'system', $args) ) {
        # refuse
    }
    CCFE::Restrict::harden_env(\%ENV);
    my $word = CCFE::Restrict::sh_quote($untrusted);

=head1 DESCRIPTION

The decision core for what a constrained (kiosk) menu user may do. Every
decision is a pure function of its arguments - no package globals, no terminal,
no I/O - so it is unit-testable without loading the curses program. F<ccfe.pl>
wraps these in thin helpers that add tracing and pass in its configuration.

See F<REFACTOR.md> section 2 ("preventing escape from the menu").

=head1 FUNCTIONS

=head2 denies_shell

    my $bool = CCFE::Restrict::denies_shell($restricted);

True if the interactive shell escape (F7) must be refused, i.e. whenever
restricted mode is on.

=head2 resolve

    my $r = CCFE::Restrict::resolve($allow, $args, $path);

Decide what a restricted C<system>/C<exec> command may run. Returns a hashref
C<{ why, abs, argv }>. C<why> is C<ok> (C<abs> is the absolute program to exec,
C<argv> the words with C<argv[0]> as typed), C<empty> (no words, including input
C<Text::ParseWords> considers unbalanced), C<denied>, or C<notfound> (allowlisted
but absent). The first word is resolved against C<$path> only; a word with a
slash is accepted only when it equals an absolute C<$allow> entry. A bare
C<$allow> name matches only a program found in a root-owned, non-world-writable
directory of C<$path>; an absolute entry matches exactly.

=head2 denies_verb

    my $bool = CCFE::Restrict::denies_verb($restricted, $allow, $verb, $args, $path);

True if an action verb must be refused. Only C<system> and C<exec> are gated;
they are allowed when L</resolve> accepts the command (or reports it
C<notfound>, which the caller reports). C<run>, C<menu> and C<form> are never
gated here. Returns false when not restricted.

=head2 parse_argv

    my @argv = CCFE::Restrict::parse_argv($cmd);

The single word splitter used to decide and to execute. Empty on unbalanced input.

=head2 safe_path

    my $path = CCFE::Restrict::safe_path($path, $home);

Drop empty, relative and C<$home>-rooted entries from a colon-separated PATH.

=head2 harden_env

    CCFE::Restrict::harden_env(\%ENV, $restricted);

Reduce the blast radius of every command CCFE runs: set a sane C<IFS> and strip
loader / shell-init hijack variables (C<BASH_ENV>, C<ENV>, C<CDPATH> and any
C<LD_*>). When C<$restricted> is true also set C<LESSSECURE=1> and pin C<SHELL>,
C<EDITOR>, C<VISUAL> (C</bin/false>) and C<PAGER> (C<cat>). Mutates the passed
environment hashref (defaults to C<%ENV>).

=head2 sh_quote

    my $word = CCFE::Restrict::sh_quote($s);

POSIX-sh single-quote a value so it becomes one literal shell word, immune to
metacharacters. For menu authors / argv-based execution that must template an
untrusted value into a command string safely.

=head1 SEE ALSO

L<ccfe(1)>, L<ccfe.conf(5)> (the C<restricted> and C<restricted_allow>
parameters).

=cut
