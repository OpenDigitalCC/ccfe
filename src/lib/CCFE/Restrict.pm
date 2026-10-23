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
use File::Basename qw(basename);
use File::Spec     ();
use Cwd            ();

our $VERSION = '1.60';

# True if the interactive shell escape (F7) must be refused.
sub denies_shell ($restricted) {
    return $restricted ? 1 : 0;
}

# True if a verb must be refused.  Only system:/exec: are gated -- they hand
# over the terminal or replace the process, the main escape risk (e.g. an
# editor's ":!sh").  They are allowed only when the target program's basename
# is in the allowlist.  run:/menu:/form: are never gated here.
#
#   $allow is an arrayref of permitted program basenames (may be undef/empty).
sub denies_verb ( $restricted, $allow, $verb, $args ) {
    return 0 unless $restricted;
    return 0 unless defined $verb and ( $verb eq 'system' or $verb eq 'exec' );

    my ($prog) = ( $args // '' ) =~ /^\s*(\S+)/;
    return 1 unless defined $prog;
    $prog = basename($prog);
    return 0 if grep { $_ eq $prog } @{ $allow // [] };
    return 1;
}

# Reduce the blast radius of every command CCFE runs: give children a sane
# IFS and strip loader / shell-init hijack variables.  Mutates the passed
# environment hashref (defaults to %ENV).
sub harden_env ( $env = \%ENV ) {
    $env->{IFS} = " \t\n";
    delete @{$env}{qw( BASH_ENV ENV CDPATH )};
    delete $env->{$_} for grep { /^LD_/ } keys %$env;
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

See F<REFACTOR.md> section 2 ("preventing escape from the menu").

=head1 FUNCTIONS

=head2 denies_shell

    my $bool = CCFE::Restrict::denies_shell($restricted);

True if the interactive shell escape (F7) must be refused, i.e. whenever
restricted mode is on.

=head2 denies_verb

    my $bool = CCFE::Restrict::denies_verb($restricted, $allow, $verb, $args);

True if an action verb must be refused. Only C<system> and C<exec> are gated -
they hand over the terminal or replace the process, the main escape risk (e.g.
an editor's C<:!sh>). They are allowed only when the target program's basename
appears in C<$allow> (an arrayref of permitted basenames, possibly undef or
empty). C<run>, C<menu> and C<form> are never gated here. Returns false when not
restricted.

=head2 harden_env

    CCFE::Restrict::harden_env(\%ENV);

Reduce the blast radius of every command CCFE runs: set a sane C<IFS> and strip
loader / shell-init hijack variables (C<BASH_ENV>, C<ENV>, C<CDPATH> and any
C<LD_*>). Mutates the passed environment hashref (defaults to C<%ENV>).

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
