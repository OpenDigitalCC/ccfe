package CCFE::Test::Env;

# What every test file that runs (or loads) ccfe shares: a hermetic HOME and
# the strict mode of the gate.  CCFE::Test::Pty loads this, so a pty test gets
# both; a test without a pty says
#
#     use CCFE::Test::Env;
#
# on its own.
#
# Hermetic home.  Loading this module points HOME and the XDG base directories
# at a private temp tree for the rest of the test process, so the program under
# test never reads the developer's real ~/.config/ccfe or writes to
# ~/.local/share/ccfe, and tests running side by side (prove -j) cannot share
# per-user state.  A test that wants its own HOME just sets $ENV{HOME} after
# loading this module.  CCFE_TEST_REAL_HOME=1 turns this off.
#
# Strict mode.  CCFE_REQUIRE_PTY=1 (set by `make check`) means a green run never
# hides a quiet skip: a file that would skip for lack of a pty, of Curses, of
# the installer, a failed install, a missing tool or because it runs as root
# FAILS instead.  This module enforces that for every test file by wrapping
# Test::Builder's plan() (skip_all) and skip(), so a new test cannot forget it.
# The one skip that stays a skip is a module that is optional by design at run
# time (Text::CharWidth): the TAP line still names it.

use strict;
use warnings;
use File::Temp qw(tempdir);
use Test::Builder ();

our $HOME;
unless ( $ENV{CCFE_TEST_REAL_HOME} ) {
    $HOME = tempdir( 'ccfe-test-home-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    @ENV{qw(HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME XDG_STATE_HOME)} =    ## no critic (Variables::RequireLocalizedPunctuationVars)
      ( $HOME, "$HOME/.config", "$HOME/.local/share", "$HOME/.cache",
        "$HOME/.local/state" );
}

# True when HOME is the private tree of this process.
sub hermetic {
    return ( defined $HOME && $ENV{HOME} eq $HOME ) ? 1 : 0;
}

sub strict {
    return ( $ENV{CCFE_REQUIRE_PTY} // '' ) =~ /^(?:1|yes|true)$/i ? 1 : 0;
}

# Skip reasons that stay skips under strict mode: a module the program treats
# as optional at run time.
sub optional_skip {
    my ($reason) = @_;
    return ( $reason // '' ) =~ /Text::CharWidth/ ? 1 : 0;
}

# The wrappers.  Installed once, when the module loads under strict mode (the
# value is read per call, so a test can still switch the mode off locally).
{
    no warnings 'redefine';    ## no critic (TestingAndDebugging::ProhibitNoWarnings)
    my $plan = \&Test::Builder::plan;
    my $skip = \&Test::Builder::skip;

    *Test::Builder::plan = sub {
        my ( $self, $cmd, $arg ) = @_;
        if (   strict()
            && defined $cmd
            && $cmd eq 'skip_all'
            && !optional_skip($arg) )
        {
            $plan->( $self, tests => 1 );
            $self->ok( 0, "skip refused (CCFE_REQUIRE_PTY=1): " . ( $arg // 'no reason' ) );
            exit 1;
        }
        return $plan->(@_);
    };

    *Test::Builder::skip = sub {
        my ( $self, $why, @rest ) = @_;
        if ( strict() && !optional_skip($why) ) {
            local $Test::Builder::Level = $Test::Builder::Level + 1;
            return $self->ok( 0, "skip refused (CCFE_REQUIRE_PTY=1): " . ( $why // 'no reason' ) );
        }
        return $skip->( $self, $why, @rest );
    };
}

1;
