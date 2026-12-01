package CCFE::Generate::Tools;

# A description of tools -> CCFE menu and form data.
#
# A tool is a command with named inputs.  from_manifest() reads a list of
# them -- each with the words of its command, a JSON Schema of its inputs and
# the order they go on the command line -- and returns the description of a
# menu with one item per tool and one form per tool that takes input.
# from_mcp_tools() turns the tool list of a Model Context Protocol server into
# such a manifest, each tool run through `ccfe-gen mcp-call`.  The files are
# written by CCFE::Generate::CtrlExec::files().  Pure: no I/O, no terminal.
#
# A tool's inputs become fields by the rules ctrl-exec scripts follow (see
# CCFE::Generate::CtrlExec): the same checks apply to every word that reaches
# the generated text, and a tool that cannot be mapped safely gets no item and
# a warning instead.

use v5.36;
use Carp                     qw(croak);
use JSON::PP                 ();
use CCFE::Generate::CtrlExec ();

our $VERSION = '3.2';

my $NAME_RE = qr/\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/;
my $MENU_RE = qr/\A[A-Za-z0-9][A-Za-z0-9_-]*\z/;
my $WORD_RE = qr{\A[A-Za-z0-9_.,:=\@/+-]+\z};
my $PROP_RE = qr/\A[A-Za-z0-9][A-Za-z0-9_.-]*\z/;

my $JSON = JSON::PP->new->utf8->canonical;

sub _plain ($v) { return ( defined $v && !ref $v ) ? 1 : 0 }

# parse_manifest($text) -> ($doc, $error)
sub parse_manifest ($text) {
    my $doc = eval { $JSON->decode( $text // '' ) };
    return ( undef, 'the tool description is not JSON' ) if !defined $doc;
    return ( undef, 'the tool description is not a JSON object' )
      if ref $doc ne 'HASH';
    return ( undef, 'the tool description has no "tools" list' )
      if ref $doc->{tools} ne 'ARRAY';
    return ( $doc, undef );
}

# The words of a tool's command, the program first, or ( undef, reason ).
sub _command ($tool) {
    my $cmd = $tool->{command};
    return ( undef, '"command" is not a list of words' )
      if ref $cmd ne 'ARRAY' || !@{$cmd} || grep { !_plain($_) } @{$cmd};
    my ( $prog, @rest ) = @{$cmd};
    my $word = eval { CCFE::Generate::CtrlExec::program_word($prog) };
    return ( undef, 'the program cannot be written as a word' )
      if !defined $word;
    for my $w (@rest) {
        return ( undef,
                'command word "'
              . CCFE::Generate::CtrlExec::shown($w)
              . '" is not a plain word' )
          if $w !~ $WORD_RE;
    }
    return ( [ $word, @rest ] );
}

# What one tool becomes: { form => \%form } when it takes input,
# { action => 'run(argv):...' } when it takes none, or nothing after a
# warning.  `summary` is its description for the menu.
sub _tool ( $tool, $name, $warn ) {
    my ( $words, $why ) = _command($tool);
    if ( !$words ) {
        push @{$warn}, "tool $name: not offered: $why";
        return;
    }
    my ( $fields, $tokens, $info ) =
      CCFE::Generate::CtrlExec::schema_fields(
        { arguments => $tool->{arguments}, argv => $tool->{argv} },
        $name, $warn, what => 'tool' );
    if ( !$fields ) {
        push @{$warn}, "tool $name: not offered: $tokens";
        return;
    }
    push @{$warn},
      "tool $name: no argv, so the argument order is implicit (sorted by name)"
      if $info->{implicit};
    push @{$warn},
      "tool $name: "
      . join( ', ',
        map { CCFE::Generate::CtrlExec::shown($_) } @{ $info->{unused} } )
      . ' not in argv, so not offered'
      if @{ $info->{unused} };

    my $read_only = $tool->{read_only}       ? 1 : 0;
    my $harm      = $tool->{destructive}     ? 1 : 0;
    my $confirm   = ( !$read_only || $harm ) ? 1 : 0;
    my $filter;
    if ( defined $tool->{filter} ) {
        if ( _plain( $tool->{filter} ) && $tool->{filter} eq 'json' ) {
            $filter = 'json';
        }
        else {
            push @{$warn},
              "tool $name: only the json filter is known; none set";
        }
    }
    my $args = join ' ', @{$words}, @{$tokens};
    my %made = ( summary => $tool->{description} );
    if ( !@{$fields} ) {
        $made{action} = 'run(argv' . ( $confirm ? ',confirm' : '' ) . "):$args";
        $made{filter} = $filter if defined $filter;
        return \%made;
    }
    my $desc =
      CCFE::Generate::CtrlExec::first_sentence( $tool->{description}, 76 );
    $made{form} = {
        title => $name,
        top   => [
            ( length $desc ? $desc : $name ),
            CCFE::Generate::CtrlExec::risk_line( $read_only, $harm )
        ],
        fields => $fields,
        action => {
            verb => 'run',
            opts => [ 'argv', ( $confirm ? 'confirm' : () ) ],
            args => $args,
        },
        ( defined $filter ? ( filter => $filter ) : () ),
    };
    return \%made;
}

# from_manifest(\%doc, name => 'NAME')
#   -> ( { menu => .., forms => { .. }, name => .. }, \@warnings )
sub from_manifest ( $doc, %opt ) {
    croak 'from_manifest: a tool description is a hash' if ref $doc ne 'HASH';
    my $name = $opt{name} // $doc->{name} // 'tools';
    croak 'name: bad menu name "'
      . CCFE::Generate::CtrlExec::shown($name) . '"'
      if !_plain($name) || $name !~ $MENU_RE;

    my ( @warn, %forms, @items, %seen, %id_seen );
    my $n = 0;
    for my $tool ( @{ ref $doc->{tools} eq 'ARRAY' ? $doc->{tools} : [] } ) {
        $n++;
        if ( ref $tool ne 'HASH' || !_plain( $tool->{name} ) ) {
            push @warn, "tool number $n: no name; not offered";
            next;
        }
        my $tn = $tool->{name};
        if ( $tn !~ $NAME_RE ) {
            push @warn,
                'tool "'
              . CCFE::Generate::CtrlExec::shown($tn)
              . '": the name is not a plain word; not offered';
            next;
        }
        if ( $seen{$tn}++ ) {
            push @warn, "tool $tn: named twice; the first one is offered";
            next;
        }
        my $made = _tool( $tool, $tn, \@warn ) or next;

        ( my $base = 'T_' . uc $tn ) =~ s/[^A-Z0-9_-]/_/g;
        my ( $id, $k ) = ( $base, 1 );
        $id = $base . '_' . ++$k while $id_seen{$id};
        $id_seen{$id} = 1;
        my $desc =
          CCFE::Generate::CtrlExec::first_sentence( $made->{summary}, 0 );
        my %item = (
            id    => $id,
            descr => length $desc
            ? CCFE::Generate::CtrlExec::cut_text( "$tn - $desc", 76 )
            : $tn,
        );

        if ( $made->{form} ) {
            $forms{$tn} = $made->{form};
            $item{action} = "form:$name.d/$tn";
        }
        else {
            $item{action} = $made->{action};
            $item{filter} = $made->{filter} if defined $made->{filter};
        }
        push @items, \%item;
    }
    croak 'no tool in the description could be offered' unless @items;

    my $title = CCFE::Generate::CtrlExec::first_sentence( $doc->{title}, 60 );
    my $about =
      CCFE::Generate::CtrlExec::first_sentence( $doc->{description}, 76 );
    my $menu = {
        title => length $title ? $title : $name,
        top   => [
            ( length $about ? $about : 'Choose a tool.' ),
            'Generated from a tool description.'
        ],
        items => \@items,
    };
    return ( { menu => $menu, forms => \%forms, name => $name }, \@warn );
}

# The argv of an MCP tool: one flag per property, the required ones first.
# A boolean is a bare flag, anything else --NAME=VALUE, an array one flag per
# value.  Returns ( \@argv ) or ( undef, reason ).
sub _mcp_argv ($schema) {
    my $props =
      ref $schema->{properties} eq 'HASH' ? $schema->{properties} : {};
    my %req =
      map  { $_ => 1 }
      grep { _plain($_) }
      @{ ref $schema->{required} eq 'ARRAY' ? $schema->{required} : [] };
    my @argv;
    for my $p (
        sort { ( $req{$b} // 0 ) <=> ( $req{$a} // 0 ) || $a cmp $b }
        keys %{$props}
      )
    {
        return ( undef,
                'input "'
              . CCFE::Generate::CtrlExec::shown($p)
              . '" has a name that cannot be a flag' )
          if $p !~ $PROP_RE;
        my $type = ref $props->{$p} eq 'HASH' ? $props->{$p}{type} : undef;
        $type = ( grep { _plain($_) && $_ ne 'null' } @{$type} )[0]
          if ref $type eq 'ARRAY';
        $type = 'string' if !_plain($type);
        push @argv,
          $type eq 'boolean' ? { arg => $p, flag => "--$p" }
          : $type eq 'array'
          ? { arg => $p, flag => "--$p=", repeat => JSON::PP::true }
          : { arg => $p, flag => "--$p=" };
    }
    return ( \@argv );
}

# from_mcp_tools( \@tools, url => $url, caller => 'ccfe-gen',
#                 token_file => $path, insecure => 0|1, name => .., title => .. )
#   -> ( \%manifest, \@warnings )
# @tools is the `tools` list of an MCP tools/list result.  Each tool is run
# as `CALLER mcp-call --url URL --tool NAME -- --INPUT=VALUE ...`.
sub from_mcp_tools ( $tools, %opt ) {
    croak 'from_mcp_tools: the tool list is a list' if ref $tools ne 'ARRAY';
    my $url = $opt{url};
    croak 'from_mcp_tools: no url' unless _plain($url) && length $url;
    croak 'url: "'
      . CCFE::Generate::CtrlExec::shown($url)
      . '" cannot be written as a plain word'
      if $url !~ $WORD_RE;
    my @call = ( $opt{caller} // 'ccfe-gen', 'mcp-call', '--url', $url );
    push @call, '--token-file', $opt{token_file} if defined $opt{token_file};
    push @call, '--insecure' if $opt{insecure};

    my ( @warn, @out );
    for my $t ( @{$tools} ) {
        next if ref $t ne 'HASH' || !_plain( $t->{name} );
        my $schema = ref $t->{inputSchema} eq 'HASH' ? $t->{inputSchema} : {};
        my ( $argv, $why ) = _mcp_argv($schema);
        if ( !$argv ) {
            push @warn,
                'tool '
              . CCFE::Generate::CtrlExec::shown( $t->{name} )
              . ": not offered: $why";
            next;
        }
        my $hints = ref $t->{annotations} eq 'HASH' ? $t->{annotations} : {};
        push @out,
          {
            name        => $t->{name},
            description => $t->{description},
            command     => [ @call, '--tool', $t->{name}, '--' ],
            arguments   => {
                type       => 'object',
                properties => $schema->{properties} // {},
                required   => $schema->{required}   // [],
            },
            argv        => $argv,
            read_only   => $hints->{readOnlyHint}    ? 1 : 0,
            destructive => $hints->{destructiveHint} ? 1 : 0,
          };
    }
    return (
        {
            name        => $opt{name},
            title       => $opt{title},
            description => 'Tools of the MCP server at ' . $url . '.',
            tools       => \@out,
        },
        \@warn
    );
}

1;

__END__

=head1 NAME

CCFE::Generate::Tools - CCFE menu and forms from a description of tools

=head1 SYNOPSIS

    use CCFE::Generate::Tools;
    use CCFE::Generate::CtrlExec;

    my ( $doc, $err ) = CCFE::Generate::Tools::parse_manifest($json_text);
    my ( $tree, $warnings ) =
      CCFE::Generate::Tools::from_manifest( $doc, name => 'site' );
    my $files = CCFE::Generate::CtrlExec::files( $tree, header => 'Generated' );

=head1 DESCRIPTION

A tool description is a JSON object:

    { "name": "site", "title": "Site tools",
      "tools": [
        { "name": "pages",
          "description": "List the pages of a site.",
          "command": [ "sitectl", "pages" ],
          "arguments": { "type": "object",
                         "properties": { "site":  { "type": "string" },
                                         "limit": { "type": "integer" } },
                         "required": [ "site" ] },
          "argv": [ { "arg": "site" }, { "arg": "limit", "flag": "--limit" } ],
          "read_only": true,
          "filter": "json" } ] }

C<command> is the program and its fixed words. C<arguments> is a JSON Schema
of the named inputs and C<argv> the order they go on the command line, with
the meaning they have in a ctrl-exec schema: see L<CCFE::Generate::CtrlExec>
for how each type becomes a field. A tool with inputs gets a form whose
action is C<run(argv)>: the command is run without a shell and every value is
one word. A tool with no inputs is a menu item that runs the command.
C<confirm> is added unless the tool says C<read_only>, and always when it says
C<destructive>.

A tool whose name, command or schema cannot be written safely is left out,
with a warning.

=head1 FUNCTIONS

=head2 parse_manifest

    my ( $doc, $error ) = CCFE::Generate::Tools::parse_manifest($text);

=head2 from_manifest

    my ( $tree, $warnings ) =
      CCFE::Generate::Tools::from_manifest( $doc, name => 'site' );

The tree is what C<CCFE::Generate::CtrlExec::files> takes. Dies when no tool
can be offered or the menu name is not a plain word.

=head2 from_mcp_tools

    my ( $doc, $warnings ) = CCFE::Generate::Tools::from_mcp_tools(
        $tools, url => 'https://host/mcp', token_file => '/etc/x/token' );

Turns the C<tools> list of a Model Context Protocol C<tools/list> result into
a tool description: each tool is run as
C<ccfe-gen mcp-call --url URL --tool NAME -- --INPUT=VALUE ...>, a boolean
input being a bare C<--INPUT> and an array one flag for each value. The
C<readOnlyHint> and C<destructiveHint> annotations decide C<confirm>; a tool
that carries neither is confirmed.

=head1 SEE ALSO

L<ccfe-gen(1)>, L<CCFE::Generate>, L<CCFE::Generate::CtrlExec>

=cut
