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
# See docs/history/REFACTOR.md ("preventing escape from the menu").

use v5.36;
use File::Basename   qw(basename dirname);
use File::Spec       ();
use Cwd              ();
use Text::ParseWords qw(shellwords);

our $VERSION = '3.0';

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

# True if a command string uses shell syntax outside single quotes: a command
# separator or control operator (; | & newline), a redirection (< >), a command
# substitution (a backtick, or $( ), or a subshell/group parenthesis.  Such a
# string was written for a shell; restricted mode refuses it rather than run
# its first word with the rest as odd arguments.  Single-quoted text and
# backslash-escaped characters are data.
sub needs_shell ( $cmd = '' ) {
    my $in_single = 0;
    my $in_double = 0;
    my @c         = split //, $cmd // '';
    for ( my $i = 0; $i < @c; $i++ ) {
        my $ch = $c[$i];
        if ($in_single)    { $in_single = 0 if $ch eq q{'}; next }
        if ( $ch eq '\\' ) { $i++;                          next }
        if ( $ch eq q{'} && !$in_double ) { $in_single = 1;           next }
        if ( $ch eq '"' )                 { $in_double = !$in_double; next }
        return 1 if $ch eq '`';
        return 1 if $ch eq '$' and ( $c[ $i + 1 ] // '' ) eq '(';
        next     if $in_double;
        return 1 if $ch =~ /[;|&<>()\n]/;
    }
    return 0;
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

    return _would_reach( $word, \%bare, \@abs, $path )
      ? { why => 'notfound', argv => \@argv }
      : $deny;
}

# For a word found on no PATH dir: true if it would have reached an allowed
# program (a bare allowlisted name, or an absolute entry of that name in one
# of the PATH dirs), so "not found" is the honest answer.  A word that merely
# shares its name with an absolute entry elsewhere is refused instead,
# whatever the host has installed.
sub _would_reach ( $word, $bare, $abs, $path ) {
    return 1 if $bare->{$word};
    my %on_path = map { $_ => 1 } grep { m{^/} } split /:/, ( $path // '' ), -1;
    return ( grep { basename($_) eq $word and $on_path{ dirname($_) } }
          @{$abs} )
      ? 1
      : 0;
}

# True if a verb must be refused.  Only system:/exec: are gated -- they hand
# over the terminal or replace the process, the main escape risk (e.g. an
# editor's ":!sh").  They are allowed only when resolve() accepts the command.
# A command that is allowlisted but not installed is not denied here (the
# caller reports "not found").  run:/menu:/form: are never gated here.
#
#   $allow is an arrayref of permitted names / absolute paths (may be undef).
#   $path  is the restricted PATH the program is resolved against (default
#          $DEFAULT_PATH).
sub denies_verb ( $restricted, $allow, $verb, $args, $path = undef ) {
    $path //= $DEFAULT_PATH;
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

# ---- trust of files and directories under restricted mode ----------------
#
# A restricted user owns their files and can chmod them, so "not writable by
# me" proves nothing.  What a restricted session may read (configuration,
# menus and forms) must instead be owned by a trusted account and be out of
# reach of every other account.  The set of trusted owners is a parameter, so
# the decision stays pure and a test can name its own uid; ccfe.pl derives the
# real set from the root account and the owner of the installed program.

# Environment variables that relocate CCFE's installed directories.  Under
# restricted mode none of them is honoured: a caller of the session could
# otherwise point configuration, menus or messages at a directory it controls.
my $GO_WRITE = oct "022";     # group or other write bits
my $STICKY   = oct "1000";    # sticky bit

my @DIR_ENV = qw(
  CCFE_PREFIX CCFE_ETC_DIR CCFE_BIN_DIR CCFE_LOG_DIR CCFE_MSG_DIR
  CCFE_OBJ_DIR CCFE_THEME_DIR CCFE_KEYMAP_DIR
);

# The directory-relocating variable names, in a stable order.
sub dir_env_vars () {
    return @DIR_ENV;
}

# Names of the directory-relocating variables that are set (non-empty) in the
# passed environment hashref (defaults to %ENV).
sub dir_env_overrides ( $env = \%ENV ) {
    return grep { defined $env->{$_} and $env->{$_} ne '' } @DIR_ENV;
}

# Delete every directory-relocating variable from the environment hashref and
# return the names that were set.  Mutates the hashref (defaults to %ENV).
sub scrub_dir_env ( $env = \%ENV ) {
    my @was = dir_env_overrides($env);
    delete @{$env}{@DIR_ENV};
    return @was;
}

# The accounts whose ownership makes a path trustworthy: root, plus any
# extra uids the caller vouches for.  Returns an arrayref of unique uids.
sub trusted_uids (@extra) {
    my %seen;
    return [ grep { defined $_ && !$seen{$_}++ } ( 0, @extra ) ];
}

# True if $path and every directory above it is owned by one of @$uids and is
# not writable by group or others.  A parent that group/others can write is
# still accepted when it carries the sticky bit and is trusted-owned (such as
# /tmp): the entry below it is itself checked, and the sticky bit stops anyone
# else replacing an entry that a trusted account owns.  The path is resolved
# first, so a symlink cannot hide an untrusted directory; a path that does not
# resolve is not trusted.
sub path_trusted ( $path, $uids ) {
    return 0 unless defined $path and length $path;
    my $real = Cwd::abs_path($path);
    return 0 unless defined $real;
    my %ok = map { $_ => 1 } @{ $uids // [] };

    my @parts = grep { length } split m{/}, $real;
    my $cur   = '';
    my @chain = ('/');
    push @chain, $cur .= "/$_" for @parts;
    for my $i ( 0 .. $#chain ) {
        my @st = lstat $chain[$i];
        return 0 unless @st;
        my ( $mode, $uid ) = @st[ 2, 4 ];
        return 0 unless $ok{$uid};
        next     unless $mode & $GO_WRITE;          # group/other cannot write
        my $is_target = $i == $#chain;
        return 0 if $is_target;
        return 0 unless -d _ && $mode & $STICKY;    # sticky parent only
    }
    return 1;
}

# True if $path lies inside any of the user-owned locations in @dirs (the
# per-user configuration and object directories), compared both as written
# and with symlinks resolved.
sub in_user_dirs ( $path, @dirs ) {
    return 0 unless defined $path;
    my @forms = ( File::Spec->canonpath($path) );
    my $real  = Cwd::abs_path($path);
    push @forms, $real if defined $real;
    for my $d ( grep { defined and length } @dirs ) {
        my @roots = ( File::Spec->canonpath($d) );
        my $rd    = Cwd::abs_path($d);
        push @roots, $rd if defined $rd;
        for my $f (@forms) {
            for my $r (@roots) {
                return 1 if $f eq $r or index( $f, "$r/" ) == 0;
            }
        }
    }
    return 0;
}

# The restricted-mode read rule: skip anything under the per-user
# directories outright, and otherwise require a trusted path.  $uids is an
# arrayref of trusted owners, $user_dirs an arrayref of per-user locations.
sub restricted_path_ok ( $path, $uids, $user_dirs ) {
    return 0 if in_user_dirs( $path, @{ $user_dirs // [] } );
    return path_trusted( $path, $uids );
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

See F<docs/history/REFACTOR.md> ("preventing escape from the menu").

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

=head2 needs_shell

    my $bool = CCFE::Restrict::needs_shell($cmd);

True if the command string uses shell syntax outside single quotes: C<;>, C<|>,
C<&>, a newline, a redirection, a parenthesis, a backtick or C<$(>. Inside double
quotes only the substitution forms count. Restricted mode refuses such a
C<run:> command instead of running its first word with the rest as arguments.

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

=head2 path_trusted

    my $bool = CCFE::Restrict::path_trusted($path, \@uids);

True if the path, resolved through symlinks, and every directory above it is
owned by one of the given uids and is not writable by group or others. A
parent that others can write is accepted only if it is sticky and trusted-owned
(like F</tmp>). A path that does not resolve is not trusted.

=head2 trusted_uids

    my $uids = CCFE::Restrict::trusted_uids(@extra);

Arrayref of the owners whose files are trusted: root plus any extra uids.

=head2 in_user_dirs

    my $bool = CCFE::Restrict::in_user_dirs($path, @user_dirs);

True if the path lies inside one of the per-user directories.

=head2 restricted_path_ok

    my $bool = CCFE::Restrict::restricted_path_ok($path, \@uids, \@user_dirs);

The rule restricted mode applies before reading a configuration file or using
an object directory: not under a per-user directory, and trusted.

=head2 dir_env_vars, dir_env_overrides, scrub_dir_env

The environment variables that relocate CCFE's installed directories, those of
them that are set, and a function that deletes them (returning the names that
were set). Restricted mode honours none of them.

=head2 sh_quote

    my $word = CCFE::Restrict::sh_quote($s);

POSIX-sh single-quote a value so it becomes one literal shell word, immune to
metacharacters. For menu authors / argv-based execution that must template an
untrusted value into a command string safely.

=head1 SEE ALSO

L<ccfe(1)>, L<ccfe.conf(5)> (the C<restricted> and C<restricted_allow>
parameters).

=cut
