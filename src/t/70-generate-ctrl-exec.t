#!/usr/bin/perl
#
# CCFE::Generate::CtrlExec: ctrl-exec discovery output in, menu and form data
# out.  The fixtures are the real schema sidecars of the ctrl-exec agent
# plugins (copied into t/data/ctrl-exec) wrapped in a discovery document.
#
# Every generated form is also written as text, parsed back by the CCFE
# parsers, and its action expanded the way ccfe expands it (quoted %{ID},
# split by the argv parser): the words the CLI would receive are checked.
#
# Pure: no install, no pty, no curses.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use JSON::PP ();
use Test::More;

require_ok('CCFE::Generate::CtrlExec') or BAIL_OUT('cannot load CCFE::Generate::CtrlExec');
require CCFE::Generate;
require CCFE::FormFile;
require CCFE::MenuFile;
require CCFE::Action;
require CCFE::Subst;
require CCFE::Restrict;

my $data = "$Bin/data/ctrl-exec";
my $json = JSON::PP->new->utf8->canonical;

sub slurp {
    my ($f) = @_;
    open( my $fh, '<', $f ) or die "read $f: $!";
    local $/;
    return scalar <$fh>;
}

my $disc = $json->decode( slurp("$data/discovery.json") );

my %TYPE = ( string => 1, ucstring => 2, numeric => 4, boolean => 8, integer => 16 );
my %opt  = (
    bool      => { yes => 1, no => 0 },
    type      => \%TYPE,
    sep_type  => { text => 1, text_center => 2, line => 3, line_double => 4 },
    separator => 256,
    no        => 0,
);

sub uncomment { return join '', grep { !/^\s*#/ } split /^/m, $_[0] }

# The parsed form, as ccfe loads it: generated text through FormFile.
sub reparse {
    my ($form) = @_;
    my ( $f, $st, $w ) = CCFE::FormFile::parse( uncomment( CCFE::Generate::form_text($form) ), \%opt );
    die "form does not parse: $st @{$w}" unless $st eq 'ok' && !@{$w};
    return $f;
}

# The words the action runs, given the values typed into the fields (id =>
# text).  This repeats what ccfe does for a run(argv) action: each field gives
# its quoted text (option, one quoted word per value of a multi-value list),
# the template is substituted once, and the result is split into words.
sub words {
    my ( $form, %typed ) = @_;
    my $f = reparse($form);
    my ( %q, %r );
    for my $fld ( @{ $f->{fields} } ) {
        next if $fld->{type} == 256;
        my $multi;
        if ( ( $fld->{list_cmd} // '' ) =~ /^[^:]+:multi-val:/ ) {
            $multi = $fld->{list_sep} // ' ';
        }
        my $def = $fld->{default} // '';
        $def =~ s/^const://;
        my $value = exists $typed{ $fld->{id} } ? $typed{ $fld->{id} } : $def;
        my %field = (
            kind          => $fld->{type} == 8 ? 'boolean' : 'plain',
            value         => $value,
            option        => $fld->{option},
            changed       => exists $typed{ $fld->{id} } ? 1 : 0,
            ignore_unchgd => $fld->{ignore_unchgd},
            yes           => 'YES',
            no            => 'NO',
            multi         => $multi,
        );
        $q{ $fld->{id} } = CCFE::Subst::field_value( {%field}, quote => 1 );
        $r{ $fld->{id} } = CCFE::Subst::field_value( {%field}, quote => 0 );
    }
    my $act = CCFE::Action::parse( $f->{action} );
    return CCFE::Restrict::parse_argv( CCFE::Subst::substitute( $act->{args}, \%q, raw => \%r ) );
}

# The text of the help line under a field.
sub _help_after {
    my ( $form, $id ) = @_;
    my @f = @{ $form->{fields} };
    for my $i ( 0 .. $#f ) {
        next unless ( $f[$i]{id} // '' ) eq $id;
        return $f[ $i + 1 ]{text} // '' if $f[ $i + 1 ] && $f[ $i + 1 ]{separator};
    }
    return '';
}

sub field_ids { return map { $_->{id} } grep { defined $_->{id} && !$_->{separator} } @{ $_[0]{fields} } }

sub field {
    my ( $form, $id ) = @_;
    my ($f) = grep { ( $_->{id} // '' ) eq $id } @{ $form->{fields} };
    return $f;
}

# ---- the whole fixture -----------------------------------------------------
my ( $tree, $warn ) = CCFE::Generate::CtrlExec::from_discovery($disc);
my $menu = $tree->{menu};
my $forms = $tree->{forms};

is( $menu->{title}, 'ctrl-exec', 'the top menu is titled ctrl-exec' );
is_deeply(
    [ sort keys %{$forms} ],
    [ sort qw(_status cert-check file-receive legacy-tool linux-audit nagios-check service-restart) ],
    'one form per script that takes no confidential input, and the status form'
);
is_deeply(
    [ map { $_->{action} } grep { $_->{id} =~ /^S_/ } @{ $menu->{items} } ],
    [ map { "form:ctrl-exec.d/$_" } qw(cert-check file-receive legacy-tool linux-audit nagios-check service-restart) ],
    'script items are sorted by name'
);
is( $menu->{items}[0]{descr}, 'Fleet status', 'the fixed items come first' );
is( $menu->{items}[0]{action}, 'run(argv):ctrl-exec-cli discovery', '  fleet status runs discovery' );
is( $menu->{items}[1]{descr}, 'Run status', '  run status' );
is( $menu->{items}[1]{action}, 'form:ctrl-exec.d/_status', '  is a form' );

like( join( "\n", @{$warn} ), qr/gone-01.*connection timed out/, 'a host with status error is skipped and noted' );
like( join( "\n", @{$warn} ), qr/cert-deploy.*input/,   'a script that takes confidential input gets no form (noted)' );
like( join( "\n", @{$warn} ), qr/config-deploy.*input/, '  config-deploy too' );
unlike( join( "\n", @{$warn} ), qr/nagios-check/, 'no note for a script that maps cleanly' );

# every text parses back clean
for my $name ( sort keys %{$forms} ) {
    my $f = eval { reparse( $forms->{$name} ) };
    ok( $f, "form $name parses back clean" ) or diag $@;
}
{
    my ( $m, $st, $w ) = CCFE::MenuFile::parse( uncomment( CCFE::Generate::menu_text($menu) ) );
    is( $st, 'ok', 'the menu parses back clean' );
    is_deeply( $w, [], '  no warnings' );
    is( scalar @{ $m->{items} }, scalar @{ $menu->{items} }, '  every item survives' );
}

# ---- nagios-check: flags and a repeat array ------------------------------------
{
    my $f = $forms->{'nagios-check'};
    is( $f->{title}, 'nagios-check', 'nagios-check: title' );
    is_deeply( [ field_ids($f) ], [qw(HOSTS A_LIST A_CHECK_CONFIG A_ALL A_CHECKS)], '  fields in argv order, after HOSTS' );
    my $h = field( $f, 'HOSTS' );
    is( $h->{list_cmd}, 'const:multi-val:"db-01","web-01"', '  HOSTS: the hosts that report the script, sorted' );
    ok( $h->{required}, '  HOSTS is required' );
    is( field( $f, 'A_LIST' )->{type}, 'boolean', '  list: boolean' );
    is( field( $f, 'A_LIST' )->{option}, '--list', '    emitting its flag' );
    is( field( $f, 'A_CHECK_CONFIG' )->{type}, 'string', '  check_config: a text field' );
    is( field( $f, 'A_CHECK_CONFIG' )->{option}, '--check-config', '    with its flag' );
    my $c = field( $f, 'A_CHECKS' );
    like( $c->{list_cmd}, qr/^const:multi-val:/, '  checks: a multi-value field' );
    ok( !defined $c->{option}, '    one bare argument per value' );
    ok( !defined $c->{list_sep}, '    a pattern with no blank in it: blank-separated' );
    unlike( _help_after( $f, 'A_CHECKS' ), qr/comma/i, '    and no comma note' );
    is( $f->{filter}, 'json', '  the output is filtered as json' );
    is( $f->{action}{verb}, 'run', '  action runs' );
    is_deeply( $f->{action}{opts}, ['argv'], '  without a shell, and no confirm for a read-only script' );
    is(
        $f->{action}{args},
        'ctrl-exec-cli run --json %{HOSTS} --script nagios-check -- %{A_LIST} %{A_CHECK_CONFIG} %{A_ALL} %{A_CHECKS}',
        '  the action'
    );

    is_deeply(
        [ words( $f, HOSTS => 'web-01 db-01', A_CHECKS => 'disk load' ) ],
        [qw(ctrl-exec-cli run --json web-01 db-01 --script nagios-check -- disk load)],
        '  hosts and checks: one argument per value'
    );
    is_deeply(
        [ words( $f, HOSTS => 'web-01', A_LIST => 'YES' ) ],
        [qw(ctrl-exec-cli run --json web-01 --script nagios-check -- --list)],
        '  a boolean gives its flag'
    );
    is_deeply(
        [ words( $f, HOSTS => 'web-01', A_ALL => 'YES', A_CHECKS => '' ) ],
        [qw(ctrl-exec-cli run --json web-01 --script nagios-check -- --all)],
        '  an empty list gives nothing'
    );
    is_deeply(
        [ words( $f, HOSTS => 'web-01', A_CHECK_CONFIG => '/etc/my file;x' ) ],
        [ 'ctrl-exec-cli', 'run', '--json', 'web-01', '--script', 'nagios-check', '--', '--check-config', '/etc/my file;x' ],
        '  a hostile value stays one argument after its flag'
    );
    is_deeply(
        [ words( $f, HOSTS => 'web-01', A_CHECKS => q{$(id) `x`} ) ],
        [ 'ctrl-exec-cli', 'run', '--json', 'web-01', '--script', 'nagios-check', '--', '$(id)', '`x`' ],
        '  substitution text is data'
    );
}

# ---- linux-audit: an enum positional --------------------------------------------
{
    my $f = $forms->{'linux-audit'};
    is_deeply( [ field_ids($f) ], [qw(HOSTS A_SUBCOMMAND)], 'linux-audit: fields' );
    my $s = field( $f, 'A_SUBCOMMAND' );
    is(
        $s->{list_cmd},
        'const:single-val:"logins","auth-failures","ports","services","disk","memory","open-files","all"',
        '  an enum is a pick-list'
    );
    ok( $s->{required}, '  required' );
    ok( !defined $s->{option}, '  no option: positional' );
    is_deeply( $f->{action}{opts}, ['argv'], '  read-only: no confirm' );
    is_deeply(
        [ words( $f, HOSTS => 'db-01', A_SUBCOMMAND => 'disk' ) ],
        [qw(ctrl-exec-cli run --json db-01 --script linux-audit -- disk)],
        '  the value is the one positional argument'
    );
}

# ---- cert-check: integers, strings, flags, required ------------------------------
{
    my $f = $forms->{'cert-check'};
    is_deeply(
        [ field_ids($f) ],
        [qw(HOSTS A_PORT A_NAME A_HOST A_STARTTLS A_WARN_DAYS A_CRIT_DAYS A_FINGERPRINT A_CA_FILE A_TIMEOUT)],
        'cert-check: fields in argv order'
    );
    is( field( $f, 'A_PORT' )->{type},   'integer', '  an integer is an integer field' );
    is( field( $f, 'A_PORT' )->{option}, '-p',      '    with its flag' );
    ok( field( $f, 'A_PORT' )->{required}, '    required' );
    ok( field( $f, 'A_NAME' )->{required}, '  name: required' );
    ok( !field( $f, 'A_HOST' )->{required}, '  host: optional' );
    is_deeply(
        [ words( $f, HOSTS => 'web-01', A_PORT => '8443', A_NAME => 'example.com', A_WARN_DAYS => '14' ) ],
        [qw(ctrl-exec-cli run --json web-01 --script cert-check -- -p 8443 -n example.com -w 14)],
        '  flags in order, optional empty ones left out'
    );
}

# ---- service-restart: not read-only, a default, a repeat array ---------------------
{
    my $f = $forms->{'service-restart'};
    is_deeply( $f->{action}{opts}, [ 'argv', 'confirm' ], 'service-restart: not read-only, so confirm' );
    is( field( $f, 'A_TEST' )->{default}, 'const:NO', '  a boolean default' );
    ok( field( $f, 'A_COMPOSE_FILE' )->{required}, '  compose_file required' );
    is_deeply(
        [ words( $f, HOSTS => 'web-01', A_COMPOSE_FILE => '/srv/a/compose.yml', A_SERVICES => 'web,db' ) ],
        [qw(ctrl-exec-cli run --json web-01 --script service-restart -- /srv/a/compose.yml web db)],
        '  one argument per comma-separated service'
    );
    is( field( $f, 'A_SERVICES' )->{list_sep}, ',', '  free-text services: comma-separated, a name may hold a blank' );
    is_deeply(
        [ words( $f, HOSTS => 'web-01', A_COMPOSE_FILE => '/x', A_SERVICES => 'my web, db' ) ],
        [ 'ctrl-exec-cli', 'run', '--json', 'web-01', '--script', 'service-restart', '--', '/x', 'my web', 'db' ],
        '    a value with a blank stays one argument'
    );
    like( _help_after( $f, 'A_SERVICES' ), qr/comma/i, '    the field help says so' );
    is_deeply(
        [ words( $f, HOSTS => 'web-01', A_TEST => 'YES', A_COMPOSE_FILE => '/x' ) ],
        [qw(ctrl-exec-cli run --json web-01 --script service-restart -- --test /x)],
        '  the test flag first'
    );
}

# ---- file-receive: destructive ----------------------------------------------------
{
    my $f = $forms->{'file-receive'};
    is_deeply( $f->{action}{opts}, [ 'argv', 'confirm' ], 'file-receive: destructive, so confirm' );
    is_deeply( [ field_ids($f) ], [qw(HOSTS A_PORT A_OUTPUT A_TIMEOUT A_STATUS)], '  fields' );
    is_deeply( $forms->{'file-receive'}{fields}[0]{list_cmd}, 'const:multi-val:"db-01"', '  only the host that reports it' );
}

# ---- legacy-tool: no schema ---------------------------------------------------------
{
    my $f = $forms->{'legacy-tool'};
    is_deeply( [ field_ids($f) ], [qw(HOSTS ARGS)], 'no schema: hosts and one free arguments field' );
    ok( !defined field( $f, 'ARGS' )->{option}, '  without an option' );
    like( field( $f, 'ARGS' )->{list_cmd}, qr/^const:multi-val:/, '  a multi-value field' );
    is_deeply( $f->{action}{opts}, [ 'argv', 'confirm' ], '  assumed destructive: confirm' );
    is( $f->{action}{args}, 'ctrl-exec-cli run --json %{HOSTS} --script legacy-tool -- %{ARGS}', '  the action' );
    is_deeply(
        [ words( $f, HOSTS => 'web-01', ARGS => '--flag a;b $HOME' ) ],
        [ 'ctrl-exec-cli', 'run', '--json', 'web-01', '--script', 'legacy-tool', '--', '--flag', 'a;b', '$HOME' ],
        '  every word one argument, never raw'
    );
    unlike( $f->{action}{args}, qr/%r\{/, '  no raw substitution anywhere' );
}

# ---- the status form ----------------------------------------------------------------
{
    my $f = $forms->{_status};
    is_deeply( [ field_ids($f) ], ['REQID'], 'status form: one field' );
    ok( field( $f, 'REQID' )->{required}, '  required' );
    is( $f->{action}{args}, 'ctrl-exec-cli status %{REQID}', '  action' );
    is_deeply( [ words( $f, REQID => 'a1b2c3d4' ) ], [qw(ctrl-exec-cli status a1b2c3d4)], '  words' );
}

# ---- a different CLI ------------------------------------------------------------------
{
    my ($t) = CCFE::Generate::CtrlExec::from_discovery( $disc, cli => '/opt/ctrl exec/cli' );
    is( $t->{menu}{items}[0]{action}, q{run(argv):'/opt/ctrl exec/cli' discovery}, 'a CLI path with a blank is quoted' );
    ok( !eval { CCFE::Generate::CtrlExec::from_discovery( $disc, cli => 'x; rm' . ' %{A}' ); 1 }, 'a CLI with a placeholder is refused' );
}

# ---- no schema detail: arguments without argv ---------------------------------------------
{
    my $d = {
        hosts => {
            'h1' => {
                status  => 'ok',
                scripts => [
                    {
                        name           => 'noargv',
                        schema_version => '1',
                        schema => { version => '1', read_only => JSON::PP::true, arguments => { type => 'object', properties => { b => { type => 'string' }, a => { type => 'string' } } } },
                    }
                ]
            }
        }
    };
    my ( $t, $w ) = CCFE::Generate::CtrlExec::from_discovery($d);
    is_deeply( [ field_ids( $t->{forms}{noargv} ) ], [qw(HOSTS A_A A_B)], 'arguments without argv: declaration order is unknown, so sorted' );
    like( join( "\n", @{$w} ), qr/noargv.*argv/, '  and a warning says the order is implicit' );
}

# ---- argv shapes that are refused ------------------------------------------------------------
{
    my $mk = sub {
        my ( $argv, $props ) = @_;
        return {
            hosts => {
                h1 => {
                    status  => 'ok',
                    scripts => [
                        {
                            name   => 'tool',
                            schema => { read_only => JSON::PP::true, arguments => { type => 'object', properties => $props // {} }, argv => $argv },
                        }
                    ]
                }
            }
        };
    };
    for my $case (
        [ 'a literal with a quote',      ['it\'s'] ],
        [ 'a literal with a placeholder', ['%{HOSTS}'] ],
        [ 'a literal with $',            ['$HOME'] ],
        [ 'a literal with a brace',      ['a}b'] ],
        [ 'an empty literal',            [''] ],
        [ 'a flag with a comma',         [ { arg => 'x', flag => '-a,-b' } ], { x => { type => 'string' } } ],
        [ 'a flag with a blank',         [ { arg => 'x', flag => '-a b' } ], { x => { type => 'string' } } ],
        [ 'a flag that is not a flag',   [ { arg => 'x', flag => 'rm' } ], { x => { type => 'string' } } ],
        [ 'an element of an unknown shape', [ [] ] ],
      )
    {
        my ( $what, $argv, $props ) = @{$case};
        my ( $t, $w ) = CCFE::Generate::CtrlExec::from_discovery( $mk->( $argv, $props ) );
        ok( !exists $t->{forms}{tool}, "refused: $what" );
        like( join( "\n", @{$w} ), qr/tool/, '  and noted' );
    }
    my ( $t, $w ) = CCFE::Generate::CtrlExec::from_discovery( $mk->( [ 'status', { arg => 'x', flag => '--x=' } ], { x => { type => 'string' } } ) );
    ok( exists $t->{forms}{tool}, 'a literal word and a --flag= option are accepted' );
    is_deeply(
        [ words( $t->{forms}{tool}, HOSTS => 'h1', A_X => 'v w' ) ],
        [ 'ctrl-exec-cli', 'run', '--json', 'h1', '--script', 'tool', '--', 'status', '--x=v w' ],
        '  literal first, then the option glued to its quoted value'
    );
}

# ---- hostile names -----------------------------------------------------------------------------
{
    my $d = {
        hosts => {
            'ok-01'      => { status => 'ok', scripts => [ { name => 'good' }, { name => 'bad name' }, { name => '-rf' }, { name => 'a;b' } ] },
            '-evil'      => { status => 'ok', scripts => [ { name => 'good' } ] },
            'a b'        => { status => 'ok', scripts => [ { name => 'good' } ] },
            "x\nitem {"  => { status => 'ok', scripts => [ { name => 'good' } ] },
            'web-01:7450' => { status => 'ok', scripts => [ { name => 'good' } ] },
        }
    };
    my ( $t, $w ) = CCFE::Generate::CtrlExec::from_discovery($d);
    is_deeply( [ sort grep { $_ ne '_status' } keys %{ $t->{forms} } ], ['good'], 'script names that are not plain words are skipped' );
    is( $t->{forms}{good}{fields}[0]{list_cmd}, 'const:multi-val:"ok-01","web-01:7450"', 'host names that are not plain words are skipped (host:port stays)' );
    like( join( "\n", @{$w} ), qr/bad name/, '  and noted' );
    my $f = reparse( $t->{forms}{good} );
    is( scalar( grep { ( $_->{id} // '' ) eq 'HOSTS' } @{ $f->{fields} } ), 1, '  the text is still one clean form' );
}

# ---- empty discovery ------------------------------------------------------------------------------
{
    my ( $t, $w ) = CCFE::Generate::CtrlExec::from_discovery( { ok => 1, hosts => {} } );
    is_deeply( [ sort keys %{ $t->{forms} } ], ['_status'], 'empty discovery: only the status form' );
    is_deeply( [ map { $_->{descr} } @{ $t->{menu}{items} } ], [ 'Fleet status', 'Run status' ], '  and the fixed items' );
    like( join( "\n", @{$w} ), qr/no scripts/, '  with a note' );
    my ( $m, $st ) = CCFE::MenuFile::parse( uncomment( CCFE::Generate::menu_text( $t->{menu} ) ) );
    is( $st, 'ok', '  the menu still parses' );
    ( $t, $w ) = CCFE::Generate::CtrlExec::from_discovery( {} );
    is( scalar @{ $t->{menu}{items} }, 2, 'a document without hosts is the same' );
}

# ---- collisions -------------------------------------------------------------------------------------
{
    my $s1 = { version => '1', read_only => JSON::PP::true, arguments => { type => 'object', properties => { a => { type => 'string' } } }, argv => [ { arg => 'a' } ] };
    my $s2 = { version => '1', read_only => JSON::PP::true, arguments => { type => 'object', properties => { b => { type => 'integer' } } }, argv => [ { arg => 'b' } ] };
    my $d  = {
        hosts => {
            'a-01' => { status => 'ok', scripts => [ { name => 'chk', schema_version => '1', schema => $s1 } ] },
            'b-01' => { status => 'ok', scripts => [ { name => 'chk', schema_version => '1', schema => $s2 } ] },
            'c-01' => { status => 'ok', scripts => [ { name => 'chk', schema_version => '1', schema => $s1 } ] },
        }
    };
    my ( $t, $w ) = CCFE::Generate::CtrlExec::from_discovery($d);
    is_deeply( [ sort grep { $_ ne '_status' } keys %{ $t->{forms} } ], [qw(chk@a-01 chk@b-01 chk@c-01)], 'same explicit version, different bodies: one form per host, suffixed' );
    like( join( "\n", @{$w} ), qr/chk.*version 1.*differ/i, '  warned' );
    is( $t->{forms}{'chk@b-01'}{fields}[0]{list_cmd}, 'const:multi-val:"b-01"', '  each form runs on its own host only' );
    is_deeply( [ field_ids( $t->{forms}{'chk@b-01'} ) ], [qw(HOSTS A_B)], '  and has that host\'s own arguments' );
    like( $t->{forms}{'chk@b-01'}{action}{args}, qr/--script chk --/, '  the script name sent to the CLI is the plain name' );
    is( scalar( grep { $_->{id} =~ /^S_/ } @{ $t->{menu}{items} } ), 3, '  an item for each' );
    is( $t->{forms}{'chk@a-01'}{title}, 'chk@a-01', '  titled with the suffix' );
    my %seen;
    my @dup = grep { $seen{$_}++ } map { $_->{id} } @{ $t->{menu}{items} };
    is_deeply( \@dup, [], '  item ids stay unique' );

    # identical bodies on every host: no collision
    $d->{hosts}{'b-01'}{scripts}[0]{schema} = $s1;
    ( $t, $w ) = CCFE::Generate::CtrlExec::from_discovery($d);
    is_deeply( [ sort grep { $_ ne '_status' } keys %{ $t->{forms} } ], ['chk'], 'the same version and body on every host: one form' );
    is( $t->{forms}{chk}{fields}[0]{list_cmd}, 'const:multi-val:"a-01","b-01","c-01"', '  all three hosts' );
    is_deeply( $w, [], '  no warning' );

    # different versions are not a collision: one form per version
    $d->{hosts}{'b-01'}{scripts}[0] = { name => 'chk', schema_version => '2', schema => { %{$s2}, version => '2' } };
    ( $t, $w ) = CCFE::Generate::CtrlExec::from_discovery($d);
    is_deeply( [ sort grep { $_ ne '_status' } keys %{ $t->{forms} } ], [qw(chk@1 chk@2)], 'different versions: one form per version' );
    is( $t->{forms}{'chk@1'}{fields}[0]{list_cmd}, 'const:multi-val:"a-01","c-01"', '  the hosts on that version' );
    like( join( "\n", @{$w} ), qr/chk.*2 schema versions/, '  noted' );
}

# ---- text safety of descriptions -----------------------------------------------------------------------
{
    my $d = {
        hosts => {
            h1 => {
                status  => 'ok',
                scripts => [
                    {
                        name   => 'odd',
                        schema => {
                            description => "Line one {with braces}.\nitem {\n id = X\n} and #hash. " . ( 'long ' x 60 ),
                            read_only   => JSON::PP::true,
                            arguments   => { type => 'object', properties => { a => { type => 'string', description => "multi\nline } text" } } },
                            argv        => [ { arg => 'a' } ],
                        },
                    }
                ]
            }
        }
    };
    my ( $t, $w ) = CCFE::Generate::CtrlExec::from_discovery($d);
    my $f = eval { reparse( $t->{forms}{odd} ) };
    ok( $f, 'a description with braces, newlines and hashes still gives a clean form' ) or diag $@;
    my @top = @{ $f->{top} };
    ok( @top <= 2, '  at most two top lines' );
    ok( length( $top[0] ) <= 78, '  the first line fits the screen' );
    is( scalar( grep { $_->{type} != 256 } @{ $f->{fields} } ), 2, '  the description text did not become fields' );
    my ( $m, $st ) = CCFE::MenuFile::parse( uncomment( CCFE::Generate::menu_text( $t->{menu} ) ) );
    is( $st, 'ok', '  nor did it break the menu' );
    ok( length( $m->{items}[-1]{descr} ) <= 78, '  item descriptions are short' );
}

# ---- repeat arrays: blanks or commas, by what the item schema allows -----------------
{
    my $one = sub {
        my ( $items, %prop ) = @_;
        my $d = {
            hosts => {
                h1 => {
                    status  => 'ok',
                    scripts => [
                        {
                            name           => 'rep',
                            schema_version => '1',
                            schema         => {
                                version   => '1',
                                read_only => JSON::PP::true,
                                arguments => { type => 'object', properties => { vals => { type => 'array', items => $items, %prop } } },
                                argv      => [ { arg => 'vals', repeat => JSON::PP::true } ],
                            },
                        }
                    ]
                }
            }
        };
        my ($t) = CCFE::Generate::CtrlExec::from_discovery($d);
        return $t->{forms}{rep};
    };
    my %cases = (
        'no item schema'                  => [ {},                                                          ',' ],
        'a plain string'                  => [ { type => 'string' },                                        ',' ],
        'an anchored word pattern'        => [ { type => 'string', pattern => '^[a-z][a-z0-9_-]*$' },        undef ],
        'a pattern with \\w and a group'  => [ { type => 'string', pattern => '^(web|db)\\w{1,3}$' },          undef ],
        'an unanchored pattern'           => [ { type => 'string', pattern => '[a-z]+' },                    ',' ],
        'a pattern with a dot'            => [ { type => 'string', pattern => '^a.c$' },                     ',' ],
        'a pattern with a space in it'    => [ { type => 'string', pattern => '^[a-z ]+$' },                 ',' ],
        'a pattern with \\s'              => [ { type => 'string', pattern => '^[a-z\\s]+$' },               ',' ],
        'a pattern of the printable set'  => [ { type => 'string', pattern => '^[ -~]+$' },                  ',' ],
        'a lookahead group'               => [ { type => 'string', pattern => '^(?=a)b$' },                  ',' ],
        'a non-capturing group of words'  => [ { type => 'string', pattern => '^(?:web|db)-[0-9]{1,2}$' },   undef ],
        'an enum with no blank'           => [ { type => 'string', enum => [qw(alpha beta)] },               undef ],
        'an enum with a blank'            => [ { type => 'string', enum => [ 'alpha one', 'beta' ] },        ',' ],
    );
    for my $name ( sort keys %cases ) {
        my ( $items, $want ) = @{ $cases{$name} };
        my $f = field( $one->($items), 'A_VALS' );
        is( $f->{list_sep}, $want, "repeat array, $name: " . ( defined $want ? 'comma-separated' : 'blank-separated' ) );
    }
}

# ---- an integer: its range goes to the help line ---------------------------------------
{
    my $f = $forms->{'cert-check'};
    like( _help_after( $f, "A_PORT" ), qr{\(1-65535\)}, "an integer with a range: the help line states it" );
}

done_testing;
