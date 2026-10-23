package CCFE::Filter;

# Output filters for a `run:` action.
#
# A menu item or a form may name a filter.  When the command has finished, the
# captured stdout is passed through it and the result is what the output
# browser shows first; the raw output stays one key away.
#
# The filter is either the built-in `json` (JSON in, a readable table or
# key: value lines out, no external program) or a command line.  A command is
# split with CCFE::Restrict::parse_argv and run WITHOUT a shell, with the raw
# stdout on its stdin.  Under restricted mode the caller passes a `resolve`
# callback (CCFE::Restrict::resolve over the allowlist) and the program must
# come back 'ok'; the built-in is always allowed because it runs nothing.
#
# Nothing here touches curses, globals or the terminal.  A filter that fails
# never loses output: apply() reports { ok => 0, notice => ... } and the caller
# keeps the raw lines.

use v5.36;
use Carp           qw(croak);
use CCFE::Capture  ();
use CCFE::Restrict ();
use Encode         qw(decode encode FB_CROAK);
use File::Temp     ();
use IO::Select     ();
use JSON::PP       ();
use POSIX          ();
use Time::HiRes    ();

our $VERSION = '2.4';

# Seconds an external filter may run before it is stopped.
our $TIMEOUT = 30;

# The columns of a table are separated by this much blank space.
my $GAP = '  ';

# Display width, when Text::CharWidth is installed (as in ccfe.pl): a wide
# (CJK) character takes two screen columns.  Without it, or in a locale that
# cannot measure the text, the width is the character count.
our $HAVE_CHARWIDTH = eval { require Text::CharWidth; 1 } ? 1 : 0;

# The screen-column width of a character string.
sub _dw ($text) {
    return length $text if $text !~ /[^\x00-\x7f]/;
    if ($HAVE_CHARWIDTH) {
        my $w = Text::CharWidth::mbswidth( encode( 'UTF-8', $text ) );
        return $w if defined $w && $w >= 0;
    }
    return length $text;
}

# json_lines($bytes) -> (\@lines, undef) | (undef, $error)
# $bytes is UTF-8 text.  The lines are UTF-8 bytes, ready for the output pad.
sub json_lines ($bytes) {
    $bytes //= '';
    my $text = eval { decode( 'UTF-8', $bytes, FB_CROAK ) };
    return ( undef, 'output is not valid UTF-8' ) unless defined $text;
    return ( undef, 'no output to filter' )       unless $text =~ /\S/;

    my $data = eval { _decode($text) };
    if ($@) {
        my $e = $@;
        $e =~ s/ at \S+ line \d+.*//s;
        $e =~ s/\s+/ /g;
        $e =~ s/\s+$//;
        return ( undef, "invalid JSON: $e" );
    }

    my @lines;
    if ( ref $data eq 'ARRAY' ) {
        if ( !@{$data} ) {
            @lines = ('(empty)');
        }
        elsif ( !grep { ref $_ ne 'CCFE::Filter::Obj' } @{$data} ) {
            @lines = _table($data);
        }
        else {
            @lines = map { _cell($_) } @{$data};
        }
    }
    elsif ( ref $data eq 'CCFE::Filter::Obj' ) {
        @lines =
          @{ $data->{keys} }
          ? ( map { _plain($_) . ': ' . _cell( $data->{h}{$_} ) }
              @{ $data->{keys} } )
          : ('(empty)');
    }
    else {
        @lines = ( _cell($data) );
    }
    return ( [ map { encode( 'UTF-8', $_ ) } @lines ], undef );
}

# ---- an order-keeping JSON reader --------------------------------------
# JSON::PP hands back unordered hashes, but the columns of a table (and the
# lines of an object) follow the document.  So the value tree is built here:
# an object is a CCFE::Filter::Obj { keys => [document order], h => {..} }, an
# array a plain arrayref, a string a plain scalar, null undef, and a number,
# true or false a CCFE::Filter::Raw holding its text.  Only the string
# unescaping (surrogate pairs and all) is left to JSON::PP.
my $MAX_DEPTH = 256;
my $STRING_RE = qr/"(?:[^"\\\x00-\x1f]|\\(?:["\\\/bfnrt]|u[0-9a-fA-F]{4}))*"/;

sub _decode ($text) {
    my $s = { t => $text, d => 0 };
    pos( $s->{t} ) = 0;
    my $v = _value($s);
    $s->{t} =~ /\G[ \t\r\n]+/gc;
    _fail( $s, 'trailing characters' ) if pos( $s->{t} ) < length $s->{t};
    return $v;
}

sub _fail ( $s, $msg ) {
    croak sprintf "%s at character offset %d\n", $msg, pos( $s->{t} ) // 0;
}

sub _string ($s) {
    my ($literal) = $s->{t} =~ /\G($STRING_RE)/gc;
    _fail( $s, 'malformed string' ) unless defined $literal;
    return JSON::PP->new->allow_nonref->decode($literal);
}

sub _value ($s) {
    _fail( $s, 'nesting too deep' ) if ++$s->{d} > $MAX_DEPTH;
    $s->{t} =~ /\G[ \t\r\n]+/gc;
    my $v;
    if ( $s->{t} =~ /\G\{/gc ) {    ## no critic (ControlStructures::ProhibitCascadingIfElse)
        $v = bless { keys => [], h => {} }, 'CCFE::Filter::Obj';
        $s->{t} =~ /\G[ \t\r\n]+/gc;
        if ( $s->{t} !~ /\G\}/gc ) {
            while (1) {
                $s->{t} =~ /\G[ \t\r\n]+/gc;
                substr( $s->{t}, pos( $s->{t} ), 1 ) eq '"'
                  or _fail( $s, 'expected a member name' );
                my $k = _string($s);
                $s->{t} =~ /\G[ \t\r\n]*:/gc or _fail( $s, "expected ':'" );
                push @{ $v->{keys} }, $k unless exists $v->{h}{$k};
                $v->{h}{$k} = _value($s);
                $s->{t} =~ /\G[ \t\r\n]+/gc;
                next if $s->{t} =~ /\G,/gc;
                last if $s->{t} =~ /\G\}/gc;
                _fail( $s, "expected ',' or '}'" );
            }
        }
    }
    elsif ( $s->{t} =~ /\G\[/gc ) {
        $v = [];
        $s->{t} =~ /\G[ \t\r\n]+/gc;
        if ( $s->{t} !~ /\G\]/gc ) {
            while (1) {
                push @{$v}, _value($s);
                $s->{t} =~ /\G[ \t\r\n]+/gc;
                next if $s->{t} =~ /\G,/gc;
                last if $s->{t} =~ /\G\]/gc;
                _fail( $s, "expected ',' or ']'" );
            }
        }
    }
    elsif ( substr( $s->{t}, pos( $s->{t} ), 1 ) eq '"' ) {
        $v = _string($s);
    }
    elsif (
        $s->{t} =~ /\G(-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)/gc
        or $s->{t} =~ /\G(true|false)/gc )
    {
        my $raw = $1;
        $v = bless \$raw, 'CCFE::Filter::Raw';
    }
    elsif ( $s->{t} =~ /\Gnull/gc ) {
        $v = undef;
    }
    else {
        _fail( $s, 'unexpected character' );
    }
    $s->{d}--;
    return $v;
}

# A value as compact JSON (document key order).
sub _compact ($v) {
    return 'null' unless defined $v;
    my $r = ref $v;
    return ${$v} if $r eq 'CCFE::Filter::Raw';
    return '[' . join( ',', map { _compact($_) } @{$v} ) . ']'
      if $r eq 'ARRAY';
    return '{'
      . join( ',',
        map { _compact($_) . ':' . _compact( $v->{h}{$_} ) } @{ $v->{keys} } )
      . '}'
      if $r eq 'CCFE::Filter::Obj';
    return JSON::PP->new->allow_nonref->encode($v);
}

# One value as a single line of text: scalars plainly, nested structures as
# compact JSON.
sub _cell ($v) {
    return 'null' unless defined $v;
    my $r = ref $v;
    return ${$v}                  if $r eq 'CCFE::Filter::Raw';
    return _plain( _compact($v) ) if $r;
    return _plain($v);
}

# No control character (newline, tab, escape ...) reaches the pad.
sub _plain ($s) {
    $s = "$s";
    $s =~ s/[\x00-\x1f\x7f]/ /g;
    return $s;
}

# Array of objects -> aligned table: a header, a rule, then a row per object.
# The columns are the union of the keys, first-seen order.
sub _table ($rows) {
    my ( @cols, %known );
    for my $row ( @{$rows} ) {
        push @cols, grep { !$known{$_}++ } @{ $row->{keys} };
    }
    my %width = map { $_ => _dw( _plain($_) ) } @cols;
    my @body;
    for my $row ( @{$rows} ) {
        my @cells =
          map { defined $row->{h}{$_} ? _cell( $row->{h}{$_} ) : '' } @cols;
        for my $i ( 0 .. $#cols ) {
            my $w = _dw( $cells[$i] );
            $width{ $cols[$i] } = $w if $w > $width{ $cols[$i] };
        }
        push @body, \@cells;
    }
    my $fmt = sub (@cells) {
        my $line = join $GAP,
          map { $cells[$_] . ' ' x ( $width{ $cols[$_] } - _dw( $cells[$_] ) ) }
          0 .. $#cols;
        $line =~ s/\s+$//;
        return $line;
    };
    return (
        $fmt->( map { _plain($_) } @cols ),
        $fmt->( map { '-' x $width{$_} } @cols ),
        map { $fmt->( @{$_} ) } @body,
    );
}

# apply($spec, $bytes, \%opt) -> { ok => 1, lines => [..] }
#                              | { ok => 0, notice => 'why' }
#
# $spec   the filter: `json`, or a command line.
# $bytes  the raw stdout of the command.
# %opt    resolve => sub($spec) -> { why, abs, argv }   restricted mode: the
#                    program must resolve to why 'ok' (CCFE::Restrict::resolve)
#         timeout => seconds   (default $TIMEOUT)
sub apply ( $spec, $bytes, $opt = {} ) {
    $spec  //= '';
    $bytes //= '';
    $spec =~ s/^\s+//;
    $spec =~ s/\s+$//;
    return { ok => 0, notice => 'empty filter' } unless length $spec;

    if ( $spec eq 'json' ) {
        my ( $lines, $err ) = json_lines($bytes);
        return defined $lines
          ? { ok => 1, lines  => $lines }
          : { ok => 0, notice => $err };
    }

    my ( $prog, @argv );
    if ( my $resolve = $opt->{resolve} ) {
        my $r    = $resolve->($spec);
        my $word = ( $r->{argv} // [] )->[0] // $spec;
        return { ok => 0, notice => "$word: not allowed" }
          if ( $r->{why} // '' ) eq 'denied'
          or ( $r->{why} // '' ) eq 'empty';
        return { ok => 0, notice => "$word: not found" }
          unless ( $r->{why} // '' ) eq 'ok';
        ( $prog, @argv ) = ( $r->{abs}, @{ $r->{argv} } );
    }
    else {
        @argv = CCFE::Restrict::parse_argv($spec);
        return { ok => 0, notice => "cannot parse filter command: $spec" }
          unless @argv;
        $prog = $argv[0];
    }

    my $res =
      _run_external( $prog, \@argv, $bytes, $opt->{timeout} // $TIMEOUT );
    return $res if $res->{notice};

    my ( $lines, $rest ) = CCFE::Capture::feed( '', $res->{out} );
    my $tail = CCFE::Capture::finish($rest);
    push @{$lines}, $tail if defined $tail;
    return { ok => 1, lines => $lines };
}

# Why a filter that ended badly failed: its status and the first line of what
# it wrote to stderr.
sub _exit_notice ( $word, $st, $errf ) {
    my $msg = '';
    seek $errf, 0, 0;
    if ( defined( my $l = <$errf> ) ) {
        chomp $l;
        $l = substr( $l, 0, 120 );
        $l =~ s/[\x00-\x1f\x7f]/ /g;
        $msg = ": $l";
    }
    return $st->{signal}
      ? "$word: killed by signal $st->{signal}$msg"
      : "$word: exit status $st->{code}$msg";
}

# Run $prog with @$argv (no shell), $bytes on its stdin, and collect its
# stdout.  Returns { out => $bytes } on exit status 0, otherwise { notice => .. }.
sub _run_external ( $prog, $argv, $bytes, $timeout ) {
    my $word = $argv->[0] // $prog;
    my $fail = sub ($why) { return { notice => $why } };

    my $in   = File::Temp->new( UNLINK => 1 );
    my $errf = File::Temp->new( UNLINK => 1 );
    binmode $in;
    print {$in} $bytes or return $fail->("$word: cannot buffer input: $!");
    $in->flush;
    seek $in, 0, 0;

    pipe( my $rd, my $wr ) or return $fail->("$word: pipe: $!");
    my $pid = fork;
    return $fail->("$word: fork: $!") unless defined $pid;
    if ( !$pid ) {
        close $rd;
        open( STDIN,  '<&', $in )   or POSIX::_exit(126);
        open( STDOUT, '>&', $wr )   or POSIX::_exit(126);
        open( STDERR, '>&', $errf ) or POSIX::_exit(126);
        { exec {$prog} @{$argv}; }
        print STDERR "cannot run $word: $!\n";
        POSIX::_exit(127);
    }
    close $wr;

    my $sel      = IO::Select->new($rd);
    my $deadline = Time::HiRes::time() + $timeout;
    my ( $out, $timed_out ) = ( '', 0 );
    while ( $sel->count ) {
        my $remaining = $deadline - Time::HiRes::time();
        if ( $remaining <= 0 ) { $timed_out = 1; last }
        next unless $sel->can_read($remaining);
        my $n = sysread $rd, my $buf, 65536;
        if ( !defined $n ) { next if $!{EINTR}; last }
        last if $n == 0;
        $out .= $buf;
    }
    close $rd;
    if ($timed_out) {
        kill 'TERM', $pid;
        Time::HiRes::sleep(0.2);
        kill 'KILL', $pid;
    }
    waitpid $pid, 0;
    my $st = CCFE::Capture::decode_status($?);

    return $fail->( "$word: timed out after $timeout second"
          . ( $timeout == 1 ? '' : 's' ) )
      if $timed_out;

    return $fail->( _exit_notice( $word, $st, $errf ) )
      if $st->{code} != 0 or $st->{signal};
    return { out => $out };
}

1;

__END__

=head1 NAME

CCFE::Filter - output filters for a C<run:> action

=head1 SYNOPSIS

    use CCFE::Filter;
    my $r = CCFE::Filter::apply( 'json', $stdout );
    if ( $r->{ok} ) { show( @{ $r->{lines} } ) }
    else            { show_raw_and_say( $r->{notice} ) }

    # restricted mode: the program must pass the allowlist
    my $r = CCFE::Filter::apply( 'sort -u', $stdout,
        { resolve => sub { CCFE::Restrict::resolve( $allow, $_[0], $path ) } } );

=head1 DESCRIPTION

A menu item or form can name a filter for its C<run:> action.  The built-in
C<json> prints an array of objects as an aligned table (columns are the union
of the keys, first-seen order), an object as C<key: value> lines and nested
values as compact JSON.  Any other value is a command line, run without a
shell with the raw stdout on its stdin.

=head1 FUNCTIONS

=head2 apply

C<apply($spec, $bytes, \%opt)> returns C<< { ok => 1, lines => [..] } >> or
C<< { ok => 0, notice => 'one line why' } >>.  Options: C<resolve> (a callback
returning L<CCFE::Restrict/resolve>'s hashref; its presence means restricted
mode) and C<timeout> in seconds (default 30).

=head2 json_lines

C<json_lines($bytes)> returns C<(\@lines, undef)> or C<(undef, $error)>.

=head1 SEE ALSO

L<CCFE::Restrict>, L<CCFE::Capture>

=cut
