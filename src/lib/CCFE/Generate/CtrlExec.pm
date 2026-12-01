package CCFE::Generate::CtrlExec;

# ctrl-exec discovery output -> CCFE menu and form data.
#
# from_discovery($doc) reads what `ctrl-exec-cli discovery --json` prints (the
# agents, each with the scripts it offers and, for a script that has one, its
# schema sidecar) and returns the description of an operator menu: a top menu
# with one item per script, and one form per script whose fields follow the
# script's `arguments` and `argv`.  files() turns that description into file
# text through CCFE::Generate.  Pure: no I/O, no terminal.
#
# Everything that reaches the generated text came from a remote host or from a
# script author, so it is checked before it is written: a script or host name
# must be a plain word, a literal `argv` word must be a plain word, a flag must
# look like a flag, and a description is flattened to one line with its braces
# changed to parentheses.  A script that cannot be mapped safely gets no form
# and a warning instead.

use v5.36;
use Carp           qw(croak);
use JSON::PP       ();
use CCFE::Generate ();
use CCFE::Subst    ();

our $VERSION = '3.2';

my $NAME_RE  = qr/\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/;
my $HOST_RE  = qr/\A[A-Za-z0-9][A-Za-z0-9._:-]{0,254}\z/;
my $LIT_RE   = qr{\A[A-Za-z0-9_.,:=\@/+-]+\z};
my $FLAG_RE  = qr/\A--?[A-Za-z0-9][A-Za-z0-9_.-]*=?\z/;
my $PLAIN_RE = qr/\A[^[:cntrl:]{}]*\z/;

my $JSON = JSON::PP->new->utf8->canonical;

# What a schema describes, as a warning names it.  CCFE::Generate::Tools sets
# it to "tool" for the time it uses the mapping below (see schema_fields).
our $WHAT = 'script';

# parse_discovery($text) -> ($doc, $error)
sub parse_discovery ($text) {
    my $doc = eval { $JSON->decode( $text // '' ) };
    if ( !defined $doc ) {
        return ( undef, 'discovery is not valid JSON: ' . _first_line($@) );
    }
    return ( undef, 'discovery is not a JSON object' )
      if ref $doc ne 'HASH';
    return ( undef, 'discovery has no "hosts" object' )
      if ref $doc->{hosts} ne 'HASH';
    return ( $doc, undef );
}

sub _first_line ($text) {
    $text //= '';
    $text =~ s/\n.*//s;
    return $text;
}

# A name as it appears in a warning: printable ASCII only.
sub _show ($text) {
    $text = '' unless defined $text;
    $text = "$text";
    $text =~ s/[^\x20-\x7e]/?/g;
    return length $text > 60 ? substr( $text, 0, 57 ) . '...' : $text;
}

# --- text helpers ------------------------------------------------------------

# One line of printable text, braces changed to parentheses so the result can
# sit in a block, cut at a word to $max characters.
sub _flat ( $text, $max = 0 ) {
    return '' if !defined $text || ref $text;
    $text =~ s/[[:cntrl:]\s]+/ /g;
    $text =~ s/\{/(/g;
    $text =~ s/\}/)/g;
    $text =~ s/\A\s+|\s+\z//g;
    return _cut( $text, $max );
}

sub _cut ( $text, $max ) {
    return $text if !$max || length $text <= $max;
    my $cut = substr $text, 0, $max - 3;
    $cut =~ s/\s+\S*\z// if $cut =~ /\s/;
    return "$cut...";
}

# The first sentence of a description.
sub _sentence ( $text, $max ) {
    $text = _flat($text);
    return '' unless length $text;
    $text =~ s/\A(.+?[.!?])(?:\s.*)?\z/$1/s;
    return _cut( $text, $max );
}

sub _true ($v) { return ( defined $v && $v ) ? 1 : 0 }

# A plain, defined, non-reference value.
sub _scalar ($v) { return ( defined $v && !ref $v ) ? 1 : 0 }

# The program that is run: a plain word, or quoted as one.
sub _program ($cli) {
    croak 'cli: no program' unless defined $cli && length $cli;
    croak "cli: unusable characters in \"$cli\""
      if $cli =~ /[[:cntrl:]{}%\$]/;
    return $cli if $cli =~ m{\A[A-Za-z0-9_./+\@:-]+\z};
    return CCFE::Subst::shell_quote($cli);
}

# A list entry of a `const:` list_cmd, or undef if the value cannot be written.
sub _list_entry ($v) {
    return unless _scalar($v) && length $v;
    return if $v   =~ /[[:cntrl:]"{}\\]/;
    ( my $e = $v ) =~ s/ /\\ /g;
    return $e;
}

sub _const_list ( $kind, @values ) {
    my @e = map { _list_entry($_) } @values;
    return if grep { !defined } @e;
    return "const:$kind:" . join( ',', map { qq{"$_"} } @e );
}

# --- discovery -> entries per script -------------------------------------------

# Why a host is not used, or undef.
sub _host_problem ( $host, $h ) {
    return 'not a plain host name' if $host !~ $HOST_RE;
    my $ok = ref $h eq 'HASH' && ( $h->{status} // '' ) eq 'ok';
    return if $ok;
    my $st = ref $h eq 'HASH' ? ( $h->{status} // 'unknown' ) : 'unknown';
    my $err =
      ref $h eq 'HASH' && _scalar( $h->{error} )
      ? ' (' . _show( $h->{error} ) . ')'
      : '';
    return 'status ' . _show($st) . $err;
}

# { script name => [ { host, version, schema, canon } ] }, hosts in name order
sub _collect ( $hosts, $warn ) {
    my %by_script;
    for my $host ( sort keys %{$hosts} ) {
        my $h       = $hosts->{$host};
        my $problem = _host_problem( $host, $h );
        if ( defined $problem ) {
            push @{$warn}, 'host ' . _show($host) . " skipped: $problem";
            next;
        }
        my $scripts = ref $h->{scripts} eq 'ARRAY' ? $h->{scripts} : [];
        for my $s ( grep { ref($_) eq 'HASH' } @{$scripts} ) {
            my $sn = $s->{name};
            if ( !_scalar($sn) || $sn !~ $NAME_RE ) {
                push @{$warn},
                    'script "'
                  . _show($sn)
                  . "\" on $host skipped: not a plain script name";
                next;
            }
            push @{ $by_script{$sn} }, _entry( $host, $s );
        }
    }
    return \%by_script;
}

sub _entry ( $host, $script ) {
    my $schema = ref $script->{schema} eq 'HASH' ? $script->{schema} : undef;
    my $v      = $script->{schema_version};
    return {
        host    => $host,
        version => ( _scalar($v) ? "$v" : undef ),
        schema  => $schema,
        canon   => $schema ? $JSON->encode($schema) : '',
    };
}

sub _takes_input ($entry) {
    return $entry->{schema} && ref $entry->{schema}{input} ? 1 : 0;
}

# --- the tree ----------------------------------------------------------------

# from_discovery(\%doc, cli => 'ctrl-exec-cli', name => 'ctrl-exec')
#   -> ( { menu => \%menu, forms => { NAME => \%form }, name => NAME }, \@warnings )
sub from_discovery ( $doc, %opt ) {
    croak 'from_discovery: a discovery document is a hash'
      if ref $doc ne 'HASH';
    my $cli  = _program( $opt{cli} // 'ctrl-exec-cli' );
    my $name = $opt{name} // 'ctrl-exec';
    croak "name: bad menu name \"$name\""
      if $name !~ /\A[A-Za-z0-9][A-Za-z0-9_-]*\z/;
    my @warn;

    my $hosts = ref $doc->{hosts} eq 'HASH' ? $doc->{hosts} : {};
    my $by    = _collect( $hosts, \@warn );

    my ( %forms, @made );    # @made: [ script name, form key ]
    for my $sn ( sort keys %{$by} ) {
        my @e = _without_input( $sn, $by->{$sn}, \@warn );
        next unless @e;
        for my $p ( _plan( $sn, \@e, \@warn ) ) {
            my $form = _script_form( $cli, $sn, $p, \@warn );
            next unless $form;
            $forms{ $p->{key} } = $form;
            push @made, [ $sn, $p->{key} ];
        }
    }
    push @warn, 'no scripts found in the discovery output' unless %forms;

    $forms{_status} = _status_form($cli);
    my $menu = _menu( $name, $cli, \%forms, \@made );
    delete $_->{summary} for values %forms;
    return ( { menu => $menu, forms => \%forms, name => $name }, \@warn );
}

# A script that takes confidential input cannot be run from a form: its
# entries are dropped, with a warning.
sub _without_input ( $sn, $entries, $warn ) {
    my @keep = grep { !_takes_input($_) } @{$entries};
    return @keep if @keep == @{$entries};
    my @in = map { $_->{host} } grep { _takes_input($_) } @{$entries};
    push @{$warn},
        "script $sn: takes confidential input on "
      . join( ', ', @in )
      . '; no form for '
      . ( @in == 1 ? 'it' : 'them' )
      . ' (run it as a job)';
    return @keep;
}

sub _menu ( $name, $cli, $forms, $made ) {
    my @items = (
        {
            id     => 'FLEET',
            descr  => 'Fleet status',
            action => "run(argv):$cli discovery"
        },
        {
            id     => 'RUNSTATUS',
            descr  => 'Run status',
            action => "form:$name.d/_status"
        },
    );
    my %id_seen = map { $_->{id} => 1 } @items;
    for my $m ( sort { $a->[1] cmp $b->[1] } @{$made} ) {
        my $key = $m->[1];
        ( my $base = 'S_' . uc $key ) =~ s/[^A-Z0-9_-]/_/g;
        my ( $id, $n ) = ( $base, 1 );
        $id = $base . '_' . ++$n while $id_seen{$id};
        $id_seen{$id} = 1;
        my $desc = _sentence( $forms->{$key}{summary}, 0 );
        push @items,
          {
            id     => $id,
            descr  => length $desc ? _cut( "$key - $desc", 76 ) : $key,
            action => "form:$name.d/$key"
          };
    }
    return {
        title => $name,
        top   => [
            'Run a script on the agents.',
            'Generated from ctrl-exec discovery.'
        ],
        items => \@items,
    };
}

# How the hosts that offer a script split into forms: a list of
# { key, hosts, schema }.
sub _plan ( $sn, $entries, $warn ) {
    my @e = @{$entries};

    # the same explicit version on two hosts with different bodies is an error
    # in the schemas, not a variant: show every host's own form
    my @clash = _clashing_versions(@e);
    if (@clash) {
        push @{$warn},
          "script $sn: hosts declare schema version $clash[0] but their "
          . "schemas differ; one form per host ($sn\@HOST)";
        return map {
            +{
                key    => "$sn\@$_->{host}",
                hosts  => [ $_->{host} ],
                schema => $_->{schema}
            }
        } @e;
    }

    my ( $groups, $order ) = _group_by_version(@e);
    if ( @{$order} == 1 ) {
        my $g = $groups->{ $order->[0] };
        return { key => $sn, hosts => $g->{hosts}, schema => $g->{schema} };
    }

    push @{$warn},
        "script $sn: "
      . scalar( @{$order} )
      . ' schema versions across hosts ('
      . join( ', ', map { $groups->{$_}{label} } @{$order} )
      . '); one form per version';
    my ( @plan, %used );
    for my $k ( @{$order} ) {
        ( my $l = $groups->{$k}{label} ) =~ s/[^A-Za-z0-9._-]/-/g;
        my ( $key, $n ) = ( "$sn\@$l", 1 );
        $key = "$sn\@$l-" . ++$n while $used{$key};
        $used{$key} = 1;
        push @plan,
          {
            key    => $key,
            hosts  => $groups->{$k}{hosts},
            schema => $groups->{$k}{schema}
          };
    }
    return @plan;
}

# Explicit (not sha256:) versions that more than one schema body claims.
sub _clashing_versions (@entries) {
    my %canon_of;
    for my $e (@entries) {
        next if !defined $e->{version} || $e->{version} =~ /\Asha256:/;
        $canon_of{ $e->{version} }{ $e->{canon} } = 1;
    }
    my @clash = sort grep { keys %{ $canon_of{$_} } > 1 } keys %canon_of;
    return @clash;
}

# ( { key => { hosts, schema, label } }, [ keys in first-seen order ] )
sub _group_by_version (@entries) {
    my ( %group, @order );
    for my $e (@entries) {
        my $k =
            defined $e->{version} ? "v:$e->{version}"
          : $e->{schema}          ? "b:$e->{canon}"
          :                         'none';
        push @order,                 $k unless $group{$k};
        push @{ $group{$k}{hosts} }, $e->{host};
        $group{$k}{schema} //= $e->{schema};
        $group{$k}{label} //=
            defined $e->{version} ? $e->{version}
          : $e->{schema}          ? 'unversioned'
          :                         'noschema';
    }
    return ( \%group, \@order );
}

# --- one script's form -------------------------------------------------------

sub _hosts_field ($hosts) {
    return {
        id       => 'HOSTS',
        label    => 'Hosts',
        type     => 'string',
        len      => 40,
        hscroll  => 1,
        required => 1,
        list_cmd => _const_list( 'multi-val', @{$hosts} ),
    };
}

sub _help ( $text, $extra = '' ) {
    my $h = _sentence( $text, 70 );
    if    ( length $h && length $extra ) { $h = "$h $extra" }
    elsif ( !length $h )                 { $h = $extra }
    return unless length $h;
    return { separator => 'text', text => $h, htab => 1 };
}

# The named inputs of a schema and the order they are rendered in:
# ( \@argv, \%properties, \%required, $implicit, $generic ), or an error text.
sub _schema_inputs ($schema) {
    my $args = $schema->{arguments};
    my $argv = $schema->{argv};
    return ( undef, '"arguments" is not an object' )
      if defined $args && ref $args ne 'HASH';
    my $props = ref $args eq 'HASH' ? ( $args->{properties} // {} ) : {};
    return ( undef, '"properties" is not an object' ) if ref $props ne 'HASH';
    return ( undef, '"argv" is not a list' )
      if defined $argv && ref $argv ne 'ARRAY';

    my %required;
    if ( ref $args eq 'HASH' && ref $args->{required} eq 'ARRAY' ) {
        %required = map { $_ => 1 } grep { _scalar($_) } @{ $args->{required} };
    }
    my ( $implicit, $generic ) = ( 0, 0 );
    if ( !defined $argv ) {
        if ( keys %{$props} ) {
            $argv     = [ map { +{ arg => $_ } } sort keys %{$props} ];
            $implicit = 1;
        }
        else {
            $argv    = [];
            $generic = defined $args ? 0 : 1;
        }
    }
    return ( $argv, $props, \%required, $implicit, $generic );
}

# The fields and command words for an argv, or ( undef, reason ).
sub _argv_fields ( $argv, $props, $required, $key, $warn ) {
    my ( @fields, @tokens, %field_id );
    my %id_seen = ( HOSTS => 1 );
    for my $el ( @{$argv} ) {
        if ( !ref $el ) {
            return ( undef,
                'argv word "' . _show($el) . '" is not a plain word' )
              if !_scalar($el) || $el !~ $LIT_RE;
            push @tokens, $el;
            next;
        }
        my $why = _bad_element($el);
        return ( undef, $why ) if defined $why;
        my $arg = $el->{arg};
        if ( !$field_id{$arg} ) {
            ( my $base = 'A_' . uc $arg ) =~ s/[^A-Z0-9_-]/_/g;
            my ( $id, $n ) = ( $base, 1 );
            $id = $base . '_' . ++$n while $id_seen{$id};
            $id_seen{$id} = 1;
            my $prop = ref $props->{$arg} eq 'HASH' ? $props->{$arg} : {};
            my ( $f, $help ) = _arg_field(
                {
                    id       => $id,
                    arg      => $arg,
                    prop     => $prop,
                    el       => $el,
                    required => $required->{$arg},
                    warn     => $warn,
                    key      => $key,
                }
            );
            return ( undef,
                'argument "' . _show($arg) . '" has an unsupported type' )
              unless $f;
            push @fields, $f, ( $help ? ($help) : () );
            $field_id{$arg} = $id;
        }
        push @tokens, '%{' . $field_id{$arg} . '}';
    }
    return ( \@fields, \@tokens, \%field_id );
}

# Why an argv element that is not a word cannot be used, or undef.
sub _bad_element ($el) {
    return 'an argv element of an unknown shape'
      unless ref $el eq 'HASH' && _scalar( $el->{arg} ) && length $el->{arg};
    return if !defined $el->{flag};
    return if _scalar( $el->{flag} ) && $el->{flag} =~ $FLAG_RE;
    return 'flag "' . _show( $el->{flag} ) . '" is not a plain flag';
}

# Returns the form description, or undef after a warning if the script cannot
# be mapped safely.  Its `summary` key (removed by the caller) is the
# description for the menu.
sub _script_form ( $cli, $sn, $plan, $warn ) {
    my $key    = $plan->{key};
    my $schema = $plan->{schema} // {};
    my ( $argv, $props, $required, $implicit, $generic ) =
      _schema_inputs($schema);
    if ( !ref $argv ) {
        push @{$warn}, "script $key: no form: $props";
        return;
    }
    push @{$warn},
      "script $key: the schema has no argv, so the argument order "
      . 'is implicit (sorted by name)'
      if $implicit;

    my ( $fields, $tokens, $field_id ) =
      _argv_fields( $argv, $props, $required, $key, $warn );
    if ( !$fields ) {
        push @{$warn}, "script $key: no form: $tokens";
        return;
    }
    if ( !$implicit && ref $schema->{argv} eq 'ARRAY' ) {
        my @unused = sort grep { !$field_id->{$_} } keys %{$props};
        push @{$warn},
            "script $key: "
          . join( ', ', map { _show($_) } @unused )
          . ' not in argv, so not offered'
          if @unused;
    }
    my @fields = ( _hosts_field( $plan->{hosts} ), @{$fields} );
    my @tokens = @{$tokens};
    if ($generic) {
        push @fields, _generic_args_fields();
        push @tokens, '%{ARGS}';
    }

    my $read_only = _true( $schema->{read_only} );
    my $destroys  = _true( $schema->{destructive} );
    my $confirm   = ( !$read_only || $destroys ) ? 1 : 0;
    my $desc      = _sentence( $schema->{description}, 76 );
    return {
        title => $key,
        top   => [
            ( length $desc ? $desc : $sn ),
            _risk_line( $read_only, $destroys )
        ],
        fields => \@fields,
        action => {
            verb => 'run',
            opts => [ 'argv', ( $confirm ? 'confirm' : () ) ],
            args => "$cli run --json %{HOSTS} --script $sn --"
              . ( @tokens ? ' ' . join( ' ', @tokens ) : '' ),
        },
        filter  => 'json',
        summary => $schema->{description},
    };
}

sub _risk_line ( $read_only, $destroys ) {
    return 'Makes no changes.' if $read_only && !$destroys;
    return 'May change the host: you are asked to confirm.';
}

# A script with no description of its inputs takes free words.
sub _generic_args_fields {
    return (
        {
            id       => 'ARGS',
            label    => 'Arguments',
            type     => 'string',
            len      => 40,
            hscroll  => 1,
            list_cmd => 'const:multi-val:""',
        },
        {
            separator => 'text',
            text      => 'Blank-separated words, one argument each.',
            htab      => 1
        },
    );
}

# --- one named input -----------------------------------------------------------

# The default of a property as text for `default = const:...`, or undef.
sub _default_text ( $prop, $arg, $key, $warn ) {
    my $default = $prop->{default};
    return unless defined $default;
    my $text;
    if ( ref $default eq 'ARRAY' ) {
        $text = join ' ', grep { _scalar($_) } @{$default};
    }
    elsif ( !ref $default ) {
        $text =
          JSON::PP::is_bool($default)
          ? ( $default ? 'YES' : 'NO' )
          : "$default";
    }
    return $text if defined $text && $text =~ $PLAIN_RE;
    push @{$warn},
        "$WHAT $key: the default of "
      . _show($arg)
      . ' cannot be written and is dropped';
    return;
}

# The JSON type of a property: a string, 'array', 'boolean', ...
sub _prop_type ($prop) {
    my $type = $prop->{type};
    if ( ref $type eq 'ARRAY' ) {
        $type = ( grep { _scalar($_) && $_ ne 'null' } @{$type} )[0];
    }
    return _scalar($type) ? $type : 'string';
}

# The pick-list of an enum, as a `const:` list, with the field length it needs.
sub _enum_list ( $enum, $repeat, $arg, $key, $warn ) {
    return unless ref $enum eq 'ARRAY' && @{$enum};
    my $list = _const_list( $repeat ? 'multi-val' : 'single-val', @{$enum} );
    if ( !defined $list ) {
        push @{$warn},
            "$WHAT $key: the choices of "
          . _show($arg)
          . ' cannot all be written; typed values only';
        return;
    }
    my ($longest) = sort { $b <=> $a } map { length } @{$enum};
    return ( $list, $longest < 8 ? 8 : $longest > 30 ? 30 : $longest );
}

# Can a value of this item schema hold a blank?  False when its enum has no
# blank in any value, or its pattern is anchored at both ends and is made of
# parts that cannot match a blank (a list of word characters, digits, and the
# like).  Anything the reading is not sure of counts as "can hold a blank".
sub _item_no_blank ($item) {
    return 0 if ref $item ne 'HASH';
    my $enum = $item->{enum};
    if ( ref $enum eq 'ARRAY' && @{$enum} ) {
        return ( grep { !_scalar($_) || /\s/ } @{$enum} ) ? 0 : 1;
    }
    return _pattern_no_blank( $item->{pattern} );
}

# The whitespace code points, as [from, to] pairs.
my @WS = (
    [ 9,      13 ],
    [ 32,     32 ],
    [ 0x85,   0x85 ],
    [ 0xA0,   0xA0 ],
    [ 0x1680, 0x1680 ],
    [ 0x2000, 0x200A ],
    [ 0x2028, 0x2029 ],
    [ 0x202F, 0x202F ],
    [ 0x205F, 0x205F ],
    [ 0x3000, 0x3000 ],
);

sub _ws_range ( $lo, $hi ) {
    return scalar grep { $lo <= $_->[1] && $hi >= $_->[0] } @WS;
}

# The code point of an atom of a character class, or undef for a class escape
# (\d, \w) that is no single character; -1 when the atom is not understood.
sub _class_atom ( $esc, $lit ) {
    if ( defined $esc ) {
        return undef if $esc =~ /\A[dw]\z/;    ## no critic (Subroutines::ProhibitExplicitReturnUndef)
        return -1 if $esc =~ /\A[A-Za-z0-9]\z/ || $esc =~ /\s/;
        return ord $esc;
    }
    return ord $lit;
}

# Can a character class (the text between the brackets) match a blank?
sub _class_no_blank ($body) {
    return 0 if $body =~ /\A\^/;
    while ( $body =~ /\G(?:\\(.)|(.))(?:-(?:\\(.)|(.)))?/gcs ) {
        my ( $lo, $hi ) = ( _class_atom( $1, $2 ), undef );
        if ( defined $3 || defined $4 ) {
            $hi = _class_atom( $3, $4 );
            return 0 if !defined $lo || !defined $hi;
        }
        else {
            $hi = $lo;
        }
        next     if !defined $lo;
        return 0 if $lo < 0 || $hi < 0 || _ws_range( $lo, $hi );
    }
    return 1;
}

# Can this pattern match a blank?  False only for an anchored pattern made of
# literal characters, \d \w \S, character classes without a blank, groups and
# alternation inside them; everything else counts as "can".
sub _pattern_no_blank ($pat) {
    return 0 unless _scalar($pat) && length $pat;
    return 0 unless $pat =~ s/\A(?:\^|\\A)//;
    return 0 unless $pat =~ s/(?<!\\)(?:\$|\\z|\\Z)\z//;
    while ( $pat =~ s/\[((?:\\.|[^\]\\])+)\]/\x01/s ) {
        return 0 unless _class_no_blank($1);
    }
    my $depth = 0;
    while ( length $pat ) {
        next
          if $pat =~ s/\A(?:\\[dwS]|\\[^A-Za-z0-9\s]|\x01|[^\s.^\$\\\[\]()|])//;
        if ( $pat =~ s/\A\((?:\?:|(?!\?))// ) {    ## no critic (ControlStructures::ProhibitCascadingIfElse)
            $depth++;
        }
        elsif ( $pat =~ s/\A\)// ) { return 0 if --$depth < 0 }
        elsif ( $pat =~ s/\A\|// ) { return 0 if $depth == 0 }
        else                       { return 0 }
    }
    return $depth == 0 ? 1 : 0;
}

# A repeated input: one value per word, unless a value can hold a blank, and
# then the values are told apart by commas.  Sets list_sep on the field and
# returns the note for its help line, or ''.
sub _repeat_separator ( $f, $prop ) {
    my $item = ref $prop->{items} eq 'HASH' ? $prop->{items} : $prop;
    return '' if _item_no_blank($item);
    $f->{list_sep} = ',';
    return 'Separate the values with commas.';
}

# The note about the range of a number, or ''.

sub _range_note ($prop) {
    my %n;
    for my $k (qw(minimum maximum)) {
        my $v = $prop->{$k};
        $n{$k} = $v if _scalar($v) && $v =~ /\A-?[0-9.]+\z/;
    }
    return "($n{minimum}-$n{maximum})" if scalar( keys %n ) == 2;
    return "(min $n{minimum})"         if exists $n{minimum};
    return "(max $n{maximum})"         if exists $n{maximum};
    return '';
}

# A BOOLEAN field: its option is the flag, or the words true and false.
sub _boolean_field ( $f, $flag, $dtext ) {
    $f->{type}    = 'boolean';
    $f->{option}  = defined $flag ? $flag : 'true,false';
    $f->{default} = 'const:' . ( ( $dtext // '' ) eq 'YES' ? 'YES' : 'NO' );
    return $f;
}

# The pick-list of a field: the values of an enum (of the items of an array),
# and for a repeated input a multi-value list even with no values to offer, so
# that every word typed is one argument.  $in carries the input's arg, key
# and warn, as _arg_field received them.
sub _choices ( $f, $prop, $repeat, $in ) {
    my ( $arg, $key, $warn ) = @{$in}{qw(arg key warn)};
    my $enum = $prop->{enum};
    $enum = $prop->{items}{enum} if $repeat && ref $prop->{items} eq 'HASH';
    my ( $list, $len ) = _enum_list( $enum, $repeat, $arg, $key, $warn );
    $f->{len} = $len if defined $len && !$repeat;
    $list //= 'const:multi-val:""' if $repeat;
    $f->{list_cmd} = $list         if defined $list;
    return;
}

# One field for a named input, described by a hashref: id, arg, prop, el (the
# argv element), required, warn and key.  Returns ($field, $help) or nothing
# for a type that cannot be offered.
sub _arg_field ($in) {
    my ( $id, $arg, $prop, $el, $required, $warn, $key ) =
      @{$in}{qw(id arg prop el required warn key)};
    my $type = _prop_type($prop);
    return if $type eq 'object';

    my $flag   = $el->{flag};
    my $repeat = ( _true( $el->{repeat} ) || $type eq 'array' ) ? 1 : 0;
    my $dtext  = _default_text( $prop, $arg, $key, $warn );
    my %f      = ( id => $id, label => _cut( _flat($arg), 30 ) );

    if ( $type eq 'boolean' && !$repeat ) {
        return (
            _boolean_field( \%f, $flag, $dtext ),
            _help( $prop->{description} )
        );
    }

    @f{qw(type len hscroll)} = ( 'string', 30, 1 );
    $f{required}             = 1     if $required;
    $f{option}               = $flag if defined $flag;

    _choices( \%f, $prop, $repeat, $in );

    my $note = '';
    if ( !$repeat && ( $type eq 'integer' || $type eq 'number' ) ) {
        @f{qw(type len)} = ( $type eq 'integer' ? 'integer' : 'numeric', 10 );
        delete $f{hscroll};
        $note = _range_note($prop);
    }
    $note = _repeat_separator( \%f, $prop ) if $repeat;
    my $has_default = defined $dtext && length $dtext;
    $f{default} = "const:$dtext" if $has_default;

    # an optional positional input left alone adds no argument at all
    $f{ignore_unchgd} = 1
      if !$required && !defined $flag && !$repeat && !$has_default;
    return ( \%f, _help( $prop->{description}, $note ) );
}

sub _status_form ($cli) {
    return {
        title => 'Run status',
        top   => [
            'Show the state and result of a run.',
            'Enter the request id the run gave.'
        ],
        fields => [
            {
                id       => 'REQID',
                label    => 'Request id',
                type     => 'string',
                len      => 30,
                hscroll  => 1,
                required => 1
            }
        ],
        action =>
          { verb => 'run', opts => ['argv'], args => "$cli status %{REQID}" },
    };
}

# --- shared with CCFE::Generate::Tools -----------------------------------------
#
# How a schema becomes form fields does not depend on what the schema
# describes, so the other generator uses the mapping above through these.

# schema_fields( { arguments => .., argv => .. }, $name, \@warn, what => 'tool' )
#   -> ( \@fields, \@command_words, { implicit => 0|1, unused => [..] } )
#   or ( undef, $reason ) when no form can be made safely.
sub schema_fields ( $schema, $key, $warn, %opt ) {
    local $WHAT = $opt{what} // $WHAT;
    my ( $argv, $props, $required, $implicit, $generic ) =
      _schema_inputs($schema);
    return ( undef, $props ) if !ref $argv;
    my ( $fields, $tokens, $field_id ) =
      _argv_fields( $argv, $props, $required, $key, $warn );
    return ( undef, $tokens ) if !$fields;
    my @unused =
      ( !$implicit && ref $schema->{argv} eq 'ARRAY' )
      ? sort grep { !$field_id->{$_} } keys %{$props}
      : ();
    my @f = @{$fields};
    my @w = @{$tokens};

    if ($generic) {
        push @f, _generic_args_fields();
        push @w, '%{ARGS}';
    }
    return ( \@f, \@w, { implicit => $implicit, unused => \@unused } );
}

sub program_word   ($program)       { return _program($program) }
sub first_sentence ( $text, $max )  { return _sentence( $text, $max ) }
sub cut_text       ( $text, $max )  { return _cut( $text, $max ) }
sub shown          ($text)          { return _show($text) }
sub risk_line ( $read_only, $harm ) { return _risk_line( $read_only, $harm ) }

# files(\%tree, header => $text)
#   -> { 'NAME.menu' => text, 'NAME.d/FORM.form' => text }
sub files ( $tree, %opt ) {
    my $name   = $tree->{name} // 'ctrl-exec';
    my $header = $opt{header};
    my %out;
    $out{"$name.menu"} =
      CCFE::Generate::menu_text( $tree->{menu}, header => $header );
    for my $f ( sort keys %{ $tree->{forms} } ) {
        $out{"$name.d/$f.form"} =
          CCFE::Generate::form_text( $tree->{forms}{$f}, header => $header );
    }
    return \%out;
}

1;

__END__

=head1 NAME

CCFE::Generate::CtrlExec - CCFE menu and forms from ctrl-exec discovery output

=head1 SYNOPSIS

    use CCFE::Generate::CtrlExec;

    my ( $doc, $err ) = CCFE::Generate::CtrlExec::parse_discovery($json_text);
    my ( $tree, $warnings ) = CCFE::Generate::CtrlExec::from_discovery($doc);
    my $files = CCFE::Generate::CtrlExec::files($tree);
    # { 'ctrl-exec.menu' => '...', 'ctrl-exec.d/nagios-check.form' => '...', ... }

=head1 DESCRIPTION

Turns the JSON of C<ctrl-exec-cli discovery --json> into the description of an
operator menu for CCFE: a top menu with one item per script and one form per
script. Pure: no files, no terminal.

=head2 The menu

The first items are fixed: B<Fleet status> (C<ctrl-exec-cli discovery>) and
B<Run status>, a form that asks for a request id and runs C<ctrl-exec-cli
status>. After them comes one item per script name, the union over every host
with status C<ok>, sorted.

=head2 A script's form

The first field, C<HOSTS>, is a multi-value pick-list of the hosts that report
the script. Then one field per input of the script's schema, in the order of
its C<argv>:

=over 4

=item boolean

A C<BOOLEAN> field whose option is the C<flag> (nothing is written when it is
NO).

=item string

A text field; its option is the C<flag>, if any.

=item integer, number

An C<integer> is an C<INTEGER> field: an optional leading C<-> and digits. A
C<minimum> and C<maximum> are stated under the field (the field itself does not
check a range). A C<number> is a C<NUMERIC> field, which also accepts a sign,
comma and point. The script or the agent's argument check rejects what it
cannot take.

=item enum

A single-value pick-list of the values.

=item array (C<repeat>)

A multi-value field with one argument per value, and a pick-list of
C<items.enum> when there is one. The values are blank-separated when the item
schema rules a blank out (an C<enum> with no blank in a value, or an anchored
C<pattern> that cannot match one); otherwise they are comma-separated
(C<list_sep> C<,>), which the field help says.

=back

A C<default> is the field default, a name in C<required> makes the field
required, and the first sentence of the C<description> is shown under the
field. A string in C<argv> is written into the command as it is (it must be a
plain word). An optional input with no flag and no default is left out of the
command when the field is not touched.

The action is

    run(argv[,confirm]):ctrl-exec-cli run --json %{HOSTS} --script NAME -- ...

with C<filter> C<json>. C<confirm> is added unless the schema says C<read_only>,
and always when it says C<destructive>. Field values are quoted words, never
raw text, and the command is run without a shell.

A script with no schema, or a schema with no C<arguments>, gets one free
C<ARGS> field: one argument for each blank-separated word.

=head2 Scripts that get no form

A script whose schema has an C<input> section needs confidential input, which a
form cannot supply: it gets no form and a warning. So does a script whose
C<argv> holds a word that is not a plain word, a flag that is not a flag, or an
input of type C<object>.

=head2 Differing schemas

Two hosts that report the same C<schema_version> with different schemas is an
error in the schemas: a warning, and one form per host named C<NAME@HOST>. Hosts
that report different versions get one form per version, named
C<NAME@VERSION>.

=head1 FUNCTIONS

=head2 parse_discovery

    my ( $doc, $error ) = parse_discovery($text);

=head2 from_discovery

    my ( $tree, $warnings ) = from_discovery( $doc, cli => 'ctrl-exec-cli', name => 'ctrl-exec' );

C<$tree> is C<< { menu, forms => { KEY => form }, name } >>, ready for
L<CCFE::Generate>. C<$warnings> lists what was skipped and why. Dies on a
C<cli> or C<name> that cannot be written safely.

=head2 schema_fields, program_word, first_sentence, cut_text, shown, risk_line

The mapping from a schema to form fields and the text helpers, for
L<CCFE::Generate::Tools>, which makes forms from other tool descriptions by
the same rules.

=head2 files

    my $files = files( $tree, header => 'text' );

A hash of relative path to file text.

=head1 SEE ALSO

L<CCFE::Generate>, L<ccfe-gen(1)>.

=cut
