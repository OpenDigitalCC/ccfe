#!/usr/bin/perl
#
# ccfe-web end to end: a real install, the real ccfe behind it on a
# pseudo-terminal, and a client that does what the page and an assistant do --
# read the screen description, choose items, press keys.
#
# What it pins:
#   - nothing is served without the start-up key or a login cookie;
#   - a request that changes anything needs the X-CCFE header;
#   - a menu arrives as items, run: output arrives as lines with its status;
#   - system: and exec: hand over to the console and the session carries on
#     or ends as it does on a terminal;
#   - a paired assistant reads and drives the same session through /mcp.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/lib";
use File::Temp qw(tempdir);
use IO::Socket::INET;
use HTTP::Tiny;
use JSON::PP;
use Time::HiRes qw(sleep time);
use Test::More;

use CCFE::Test::Pty;
CCFE::Test::Pty->require_pty;
plan skip_all => 'Curses (libcurses-perl) not installed'
  unless eval { require Curses; 1 };

my $src    = "$Bin/..";
my $prefix = tempdir( CLEANUP => 1 );
{
    my $log = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
    plan skip_all => "install.sh failed: $log"
      unless $? == 0 && -x "$prefix/bin/ccfe-web";
}

# The menu under test replaces the installed one.
my $objs = "$prefix/share/ccfe/objects/ccfe";
open( my $mf, '>', "$objs/ccfe.menu" ) or die $!;
print {$mf} <<'EOT';
title {
  Web test menu
}
top {
  Pick one.
}
item {
  id     = RUN
  descr  = Say hello
  action = run:echo hello-out; echo hello-err >&2; exit 3
}
item {
  id     = SYS
  descr  = A program on the terminal
  action = system:true
}
item {
  id     = EXEC
  descr  = Become another program
  action = exec:sleep 30
}
item {
  id     = NONE
  descr  = No action
}
item {
  id     = FORM
  descr  = A form
  action = form:webform
}
EOT
close $mf;

open( my $ff, '>', "$objs/webform.form" ) or die $!;
print {$ff} <<'EOT';
title {
  Web test form
}
field {
  id    = NAME
  label = A name
  len   = 20
}
field {
  id    = CODE
  label = An upper-case code
  type  = UCSTRING
  len   = 10
}
field {
  id    = COUNT
  label = A whole number
  type  = INTEGER
  len   = 6
}
field {
  id      = FLAG
  label   = A yes or no
  type    = BOOLEAN
  default = const:NO
}
field {
  id       = COLOUR
  label    = One of three
  len      = 10
  list_cmd = const:single-val:"red","green","blue"
}
field {
  id     = SECRET
  label  = A secret
  len    = 20
  hidden = YES
}
action { run:
  echo "name=$CCFE_FIELD_NAME code=$CCFE_FIELD_CODE count=$CCFE_FIELD_COUNT"
  echo "flag=$CCFE_FIELD_FLAG colour=$CCFE_FIELD_COLOUR secret=$CCFE_FIELD_SECRET"
}
EOT
close $ff;

my $port = do {
    my $s = IO::Socket::INET->new(
        LocalAddr => '127.0.0.1',
        LocalPort => 0,
        Listen    => 1
    ) or die $!;
    my $p = $s->sockport;
    close $s;
    $p;
};

my $pid = open( my $out, '-|', "$prefix/bin/ccfe-web", '--auth', 'key',
    '--listen', "127.0.0.1:$port" )
  or die "cannot start ccfe-web: $!";

# Stop the server when the test ends.  The pipe is named here on purpose: a
# handle this block did not hold would be closed -- which waits for the server
# -- before the block ran to stop it.
END {
    if ($pid) {
        kill 'TERM', $pid;
        close $out;
    }
}
my $banner = <$out> // '';
my ($key) = $banner =~ m{\?key=([0-9a-f]+)};
plan tests => 37;
BAIL_OUT("ccfe-web did not start: $banner") unless $key;

my $base = "http://127.0.0.1:$port";
my $http = HTTP::Tiny->new( max_redirect => 0, timeout => 10 );
my $json = JSON::PP->new->utf8;

# ---- nothing without the key ----
is( $http->get("$base/")->{status},       401, 'the page is refused without a key' );
is( $http->get("$base/screen")->{status}, 401, 'the screen is refused without a key' );
is( $http->get("$base/?key=00")->{status}, 403, 'a wrong key is refused' );

my $in = $http->get("$base/?key=$key");
is( $in->{status}, 303, 'the key is accepted' );
my ($cookie) = ( $in->{headers}{'set-cookie'} // '' ) =~ /^(ccfe_sid=[0-9a-f]+)/;
ok( $cookie, 'and a login cookie is set' );
like( $in->{headers}{'set-cookie'}, qr/HttpOnly; SameSite=Strict/,
    'the cookie is HttpOnly and SameSite=Strict' );

my %person = ( Cookie => $cookie );

sub screen {
    my $r = $http->get( "$base/screen", { headers => \%person } );
    return $r->{success} ? $json->decode( $r->{content} ) : {};
}

sub wait_for {
    my ($want) = @_;
    my $end = time + 10;
    my $s;
    while ( time < $end ) {
        $s = screen();
        return $s if $want->($s);
        sleep 0.1;
    }
    return $s;
}

sub input {
    my ( $data, %hdr ) = @_;
    return $http->post(
        "$base/input",
        {
            headers => { 'Content-Type' => 'application/json', %person, %hdr },
            content => $json->encode($data)
        }
    );
}

# ---- the menu ----
my $s = wait_for( sub { ( $_[0]{screen} // '' ) eq 'menu' } );
is( $s->{title}, 'Web test menu', 'the menu arrives with its title' );
is_deeply(
    [ map { $_->{id} } @{ $s->{items} } ],
    [qw(RUN SYS EXEC NONE FORM)],
    'and its items in order'
);
is_deeply(
    [ map { $_->{verb} } @{ $s->{items} } ],
    [ 'run', 'system', 'exec', undef, 'form' ],
    'each item says which verb it is'
);
ok( scalar( grep { $_->{fn} eq 'back' } @{ $s->{keys} } ),
    'the key bar lists the back key' );

is( input( { select => 0 } )->{status},
    403, 'an action without the X-CCFE header is refused' );

# ---- run: ----
my $r = input( { select => 0, wait => JSON::PP::true }, 'X-CCFE' => 1 );
is( $r->{status}, 200, 'choosing the run: item is accepted' );
$s = wait_for( sub { ( $_[0]{screen} // '' ) eq 'output' } );
is( $s->{es}, 3, 'the output screen carries the exit status' );
ok( scalar( grep { $_->[0] eq 'O' and $_->[1] eq 'hello-out' } @{ $s->{lines} } ),
    'standard output arrives as a line' );
ok( scalar( grep { $_->[0] eq 'E' and $_->[1] eq 'hello-err' } @{ $s->{lines} } ),
    'standard error arrives marked as such' );

my ($back) = map { $_->{key} } grep { $_->{fn} eq 'back' } @{ $s->{keys} };
input( { key => $back }, 'X-CCFE' => 1 );
$s = wait_for( sub { ( $_[0]{screen} // '' ) eq 'menu' } );
is( $s->{screen}, 'menu', 'the back key returns to the menu' );
is( $s->{sel},    0,      'with the same item selected' );

# ---- an assistant beside the person ----
my $pair = $http->post( "$base/pair",
    { headers => { %person, 'X-CCFE' => 1 }, content => '' } );
my $akey = eval { $json->decode( $pair->{content} )->{key} };
ok( $akey, 'the person can make a key for an assistant' );

sub mcp {
    my ( $method, $params ) = @_;
    my $resp = $http->post(
        "$base/mcp",
        {
            headers => {
                'Content-Type' => 'application/json',
                Authorization  => "Bearer $akey"
            },
            content => $json->encode(
                { jsonrpc => '2.0', id => 1, method => $method, params => $params }
            )
        }
    );
    return $resp->{success} ? $json->decode( $resp->{content} )->{result} : undef;
}
my $tools = mcp( 'tools/list', {} );
is_deeply(
    [ sort map { $_->{name} } @{ $tools->{tools} // [] } ],
    [qw(fill press screen select type)],
    'the assistant is offered its tools'
);

# ---- a form ----
input( { select => 4 }, 'X-CCFE' => 1 );
$s = wait_for( sub { ( $_[0]{screen} // '' ) eq 'form' } );
is( $s->{title}, 'Web test form', 'the form arrives with its title' );
is_deeply(
    [ map { "$_->{id}:$_->{type}" } @{ $s->{fields} } ],
    [
        qw(NAME:string CODE:ucstring COUNT:integer FLAG:boolean COLOUR:string SECRET:string)
    ],
    'and its fields with their types'
);
my %at = map { $s->{fields}[$_]{id} => $_ } 0 .. $#{ $s->{fields} };
is( $s->{fields}[ $at{FLAG} ]{value}, 'NO', 'a default value is shown' );
ok( $s->{fields}[ $at{COLOUR} ]{list}, 'a field with a list says so' );
ok( $s->{fields}[ $at{SECRET} ]{hidden}, 'a hidden field says so' );

# Values are held to what the keyboard would let in.
input(
    {
        form => {
            set => {
                NAME   => 'Ada',
                CODE   => 'ab-1',
                COUNT  => '4x2',
                FLAG   => 'yes',
                SECRET => 'hush'
            }
        }
    },
    'X-CCFE' => 1
);
$s = wait_for( sub { ( $_[0]{fields}[0]{value} // '' ) eq 'Ada' } );
is( $s->{fields}[ $at{CODE} ]{value},  'AB-1', 'an upper-case field upper-cases' );
is( $s->{fields}[ $at{COUNT} ]{value}, '42',   'an integer field keeps the digits' );
is( $s->{fields}[ $at{FLAG} ]{value},  'YES',  'a boolean takes YES' );
is( $s->{fields}[ $at{SECRET} ]{value}, undef, 'the value of a hidden field is never sent' );

# The list of a field: stand on it, press the list key, choose.
my ($list_key) = map { $_->{key} } grep { $_->{fn} eq 'list' } @{ $s->{keys} };
input( { form => { focus => 'COLOUR' }, key => $list_key }, 'X-CCFE' => 1 );
$s = wait_for( sub { ( $_[0]{screen} // '' ) eq 'list' } );
is_deeply(
    [ map { $_->{name} } @{ $s->{items} // [] } ],
    [qw(red green blue)],
    'the list key opens the list of the field'
);
input( { select => 1 }, 'X-CCFE' => 1 );
$s = wait_for(
    sub {
        ( $_[0]{screen} // '' ) eq 'form'
          and ( $_[0]{fields}[ $at{COLOUR} ]{value} // '' ) eq 'green';
    }
);
is( $s->{fields}[ $at{COLOUR} ]{value}, 'green', 'the chosen entry lands in the field' );

input( { key => 'Enter' }, 'X-CCFE' => 1 );
$s = wait_for( sub { ( $_[0]{screen} // '' ) eq 'output' } );
my $text = join "\n", map { $_->[1] // '' } @{ $s->{lines} // [] };
like( $text, qr/name=Ada code=AB-1 count=42/, 'the action runs with the values' );
like( $text, qr/flag=YES colour=green secret=hush/, 'the hidden one included' );
input( { keys => [ $back, $back ] }, 'X-CCFE' => 1 );
$s = wait_for( sub { ( $_[0]{screen} // '' ) eq 'menu' } );

# system: -- the console takes over, then the menu is back.
my $after = mcp( 'tools/call', { name => 'select', arguments => { index => 1 } } );
ok( !$after->{isError}, 'the assistant chooses the system: item' );
$s = wait_for( sub { ( $_[0]{screen} // '' ) eq 'menu' and $_[0]{sel} == 1 } );
is( $s->{sel}, 1, 'after system: the menu is back, where the person sees it too' );

# exec: -- ccfe becomes the program; the console shows it until it ends.
mcp( 'tools/call', { name => 'select', arguments => { index => 2 } } );
$s = wait_for(
    sub { ( $_[0]{screen} // '' ) eq 'console' and ( $_[0]{what} // '' ) eq 'exec' }
);
is( $s->{what}, 'exec', 'exec: hands the terminal to the program' );
mcp( 'tools/call', { name => 'press', arguments => { keys => ['^C'] } } );
$s = wait_for( sub { ( $_[0]{screen} // '' ) eq 'ended' } );
is( $s->{screen}, 'ended', 'when the program ends, so does the session' );

input( { restart => JSON::PP::true }, 'X-CCFE' => 1 );
$s = wait_for( sub { ( $_[0]{screen} // '' ) eq 'menu' } );
is( $s->{screen}, 'menu', 'and it can be started again' );
