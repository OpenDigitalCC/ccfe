package CCFE::Test::LogGate;

# Fail a pty test when the program under test logged Perl warnings.
#
# Once curses owns the screen, ccfe routes Perl warnings ($SIG{__WARN__}) into
# its log file instead of STDERR, where nothing looks at them.  A test that
# ends with
#
#     CCFE::Test::LogGate->no_warnings( $prefix, 'no warnings in the ccfe log' );
#
# turns a "Use of uninitialized value ... at ccfe.pl line N." that scrolled
# past unseen into a test failure.  The log of an instance installed with
# `install.sh -p $prefix` is the user's own state-directory log
# ($XDG_STATE_HOME/ccfe/ccfe.log; the hermetic HOME of CCFE::Test::Pty points it
# at a private temp tree).  A prefix that has a log/ directory of its own is read
# as "$prefix/log/<user>.log" instead.  Pass a prefix or the log file itself.
#
# Only core modules are used.

use strict;
use warnings;
use Test::More ();

# A warning is either a well-known runtime category or perl's standard
# "... at FILE line N." location suffix.
# (Under /x a literal space is ignored, so the location suffix spells its
# spaces as [ ]; written with plain spaces it matched nothing.)
my $AT_LINE   = qr/[ ]at[ ]\S+[ ]line[ ]\d+/x;
my $INPUT_POS = qr/,[ ]<\S+>[ ](?:line|chunk)[ ]\d+/x;
my @PATTERNS  = (
    qr/^Use of uninitialized value/,
    qr/^Use of .* in /,
    qr/ isn't numeric in /,
    qr/ $AT_LINE (?: $INPUT_POS )? \. \s* $/x,
);

# Warnings ccfe.pl is known to emit that nobody has fixed yet, keyed on the
# message with perl's "at FILE line N" suffix removed, so an edit that shifts
# line numbers does not un-know it.  A warning listed here is ignored by the
# gate; ANYTHING ELSE fails.  When one is fixed in ccfe.pl, delete its entry
# so it cannot come back.
my %KNOWN = (
    'Use of uninitialized value in numeric lt (<)' =>
      'END_MARKER centring measures length($out) with $out unset',
    'Use of uninitialized value $ch in ord' =>
      'menu exit tests the key code of a $ch that holds no key',
    'Use of uninitialized value $ch in numeric eq (==)' =>
      'menu exit tests the key code of a $ch that holds no key',
    'Use of uninitialized value $es in numeric ne (!=)' =>
      'an exit status compared before it is set on some paths',
    'Use of uninitialized value $es in numeric eq (==)' =>
      'an exit status compared before it is set on some paths',
    'Use of uninitialized value in subroutine entry' =>
      'new_item / set_field_buffer called with an undefined description or value',
    'Use of uninitialized value $args in substitution (s///)' =>
      'form: call with no arguments leaves $args undefined',
    'Use of uninitialized value $args in split' =>
      'form: call with no arguments leaves $args undefined',
    'Use of uninitialized value $args in concatenation (.) or string' =>
      'form: call with no arguments leaves $args undefined',
    'Use of uninitialized value in split' =>
      'BOOLEAN field with no option list',
    'Use of uninitialized value $yes_opt in concatenation (.) or string' =>
      'BOOLEAN field with no option list',
    'Use of uninitialized value $s in concatenation (.) or string' =>
      'a run-output line logged before it is read',
    'Use of uninitialized value $prev_wdir in concatenation (.) or string' =>
      'CWD-change trace when there was no previous directory',
);

# A log line without perl's location suffix, for matching against %KNOWN.
sub _bare {
    my ($line) = @_;
    $line =~ s/ at \S+ line \d+(?:, <\S+> (?:line|chunk) \d+)?\.\s*$//;
    return $line;
}

sub _known {
    my ($line) = @_;
    return exists $KNOWN{ _bare($line) } ? 1 : 0;
}

# The log file for a prefix (or the argument itself when it is a file).
sub log_file {
    my ( $class, $where ) = @_;
    return $where if -f $where;
    if ( -d "$where/log" ) {
        my $user = ( getpwuid($>) )[0] // $ENV{USER} // '';
        return "$where/log/$user.log";
    }
    my $state = $ENV{XDG_STATE_HOME} || ( $ENV{HOME} // '' ) . '/.local/state';
    return "$state/ccfe/ccfe.log";
}

# Every log line that looks like a Perl warning, in order.  A missing log is
# itself reported: a test that ran ccfe must find the log it wrote, or the
# check would pass without reading anything.
sub warnings_in {
    my ( $class, $where ) = @_;
    my $file = $class->log_file($where);
    open( my $fh, '<', $file )
      or return ("LogGate: no ccfe log at $file ($!)");
    my $text = do { local $/ = undef; <$fh> };
    close($fh);
    return $class->warnings_in_text($text);
}

# The same scan over log text already read (for a test that rotates the log
# between runs).  Returns the warnings that are NOT on the known list.
sub warnings_in_text {
    my ( $class, $text ) = @_;
    return grep { !_known($_) } $class->all_in_text($text);
}

# Every warning-looking line, known or not.
sub all_in_text {
    my ( $class, $text ) = @_;
    my @found;
    for my $line ( split /\n/, $text // '' ) {
        push @found, $line if grep { $line =~ $_ } @PATTERNS;
    }
    return @found;
}

# Test::More assertion: the log holds no Perl warnings beyond the known list.
# $where is a prefix, a log file, or an array ref of warning lines already
# collected with warnings_in_text().
sub no_warnings {
    my ( $class, $where, $name ) = @_;
    $name //= 'no new Perl warnings in the ccfe log';
    my @w = ref $where ? @$where : $class->warnings_in($where);
    my $ok = Test::More::ok( !@w, $name );
    Test::More::diag( "warnings logged by ccfe:\n  " . join( "\n  ", @w ) )
      unless $ok;
    return $ok;
}

1;
