package CCFE::Capture;

# Pure helpers for running a child and reading what it printed.
#
# Two jobs, both free of curses, globals and I/O:
#
#   feed($carry, $chunk)  line assembly.  The output browser reads a child's
#       stream in arbitrary chunks; feed() joins the chunk to the unfinished
#       line carried from the previous one and returns the lines that are now
#       complete plus the new carry.  finish($carry) turns whatever is left at
#       end of stream (a last line with no newline) into a final line.
#       A line is whatever text sits between newlines, so a lone "0" is a
#       line like any other; carriage returns are dropped.
#
#   decode_status($wait)  turns a wait status ($?) into the exit code CCFE
#       reports: the child's own exit code, or 128+N when signal N killed it,
#       with the signal number kept apart so the display can say so.

use v5.36;

our $VERSION = '3.1';

# feed($carry, $chunk) -> (\@lines, $carry)
# $carry is the unfinished line so far ('' when there is none).
sub feed ( $carry, $chunk ) {
    my $buf = ( $carry // '' ) . ( $chunk // '' );
    $buf =~ s/\r//g;
    my @parts = split /\n/, $buf, -1;    # -1 keeps a trailing empty field
    my $rest  = pop @parts;    # text after the last newline ('' if none)
    return ( \@parts, $rest // '' );
}

# finish($carry) -> the final line, or undef when the stream ended on a newline
sub finish ($carry) {
    return ( defined $carry && length $carry ) ? $carry : undef;
}

# decode_status($?) -> { code => N, signal => S, core => 0|1 }
# code is the exit code, or 128+S for death by signal S; signal is 0 for a
# normal exit.  A status of -1 (wait failed, child not found) is code 255.
sub decode_status ($wait) {
    return { code => 255, signal => 0, core => 0 }
      if !defined $wait || $wait < 0;
    my $sig = $wait & 127;
    return {
        code   => $sig ? 128 + $sig : ( $wait >> 8 ) & 255,
        signal => $sig,
        core   => ( $wait & 128 ) ? 1 : 0,
    };
}

1;
