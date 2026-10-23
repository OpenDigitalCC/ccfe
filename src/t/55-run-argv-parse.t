#!/usr/bin/perl
#
# The `argv` option of run: -- how it parses, and what `ccfe -k` says about it.
#
# `run(argv):PROG ARGS` runs a program without a shell.  The option rides in
# the same parenthesised list as confirm/log/wait_key.  `-k` accepts it on
# run: only; on any other verb it is an authoring mistake and is flagged.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/lib";
use CCFE::Test::Env;    # hermetic HOME, strict skips
use lib "$Bin/../lib", "$Bin/lib";
use File::Temp qw(tempdir);
use Test::More;

use CCFE::Action;
use CCFE::Restrict;

my $a = CCFE::Action::parse('run(argv):printf x y');
is( $a->{verb}, 'run', 'run(argv): verb' );
is_deeply( $a->{opts}, ['argv'], '  option argv' );
is( $a->{args}, 'printf x y', '  args verbatim' );

$a = CCFE::Action::parse('run(argv,confirm):ls -l');
is_deeply( $a->{opts}, [ 'argv', 'confirm' ], 'run(argv,confirm): both options, in order' );
is( $a->{args}, 'ls -l', '  args' );

$a = CCFE::Action::parse('run(confirm,argv,wait_key):x');
is_deeply( $a->{opts}, [ 'confirm', 'argv', 'wait_key' ], 'argv combines with any option, any position' );

# needs_shell: what restricted mode refuses in a plain run: command
for my $c ( 'echo a; touch x', 'echo a && b', 'a | b', 'a > f', 'echo $(id)',
    'echo `id`', 'echo "$(id)"', 'echo "`id`"', "a\nb", 'a &', '(a)', 'echo \\; ; b' )
{
    ok( CCFE::Restrict::needs_shell($c), "needs_shell: $c" );
}
for my $c ( 'echo ok', "echo 'a; b'", 'echo "a; b"', 'echo a\;b', "echo '\$(id)'",
    'printf "%s\n" x', '' )
{
    ok( !CCFE::Restrict::needs_shell($c), "no shell needed: '$c'" );
}

my $src = "$Bin/..";
plan skip_all => 'Curses (libcurses-perl) not installed' unless eval { require Curses; 1 };
plan skip_all => "no installer at $src/install.sh"       unless -f "$src/install.sh";

my $prefix = tempdir( CLEANUP => 1 );
my $bin    = "$prefix/bin/ccfe";
my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install.sh failed: $log" unless $? == 0 && -x $bin;

my $objs = "$prefix/share/ccfe/objects/ccfe";

sub put {
    my ( $name, $text ) = @_;
    open( my $fh, '>', "$objs/$name" ) or die "write $name: $!";
    print {$fh} $text;
    close($fh);
}

sub check {
    my ($name) = @_;
    my $out = `"$bin" -k "$name" 2>&1`;
    return ( $out, $? >> 8 );
}

put( 'argvok.menu', <<'MENU' );
title { argv on run }
item {
  id     = A
  descr  = plain
  action = run(argv,confirm): echo hi
}
item {
  id     = B
  descr  = shell run
  action = run: echo hi
}
MENU

put( 'argvbad.menu', <<'MENU' );
title { argv on system }
item {
  id     = A
  descr  = misplaced
  action = system(argv): echo hi
}
MENU

put( 'argvbad.form', <<'FORM' );
title { argv on exec }
field {
  id    = X
  len   = 4
  type  = STRING
  label = X
}
action { exec(argv): echo hi }
FORM

put( 'argvokf.form', <<'FORM' );
title { argv on form run }
field {
  id    = X
  len   = 4
  type  = STRING
  label = X
}
action { run(argv): echo hi }
FORM

my ( $o, $rc ) = check('argvok');
is( $rc, 0, '-k: run(argv) in a menu is accepted' );
like( $o, qr/^OK: menu "argvok"/, '  reported OK' );

( $o, $rc ) = check('argvokf');
is( $rc, 0, '-k: run(argv) in a form action is accepted' );

( $o, $rc ) = check('argvbad');
isnt( $rc, 0, '-k: system(argv) is flagged' );
like( $o, qr/argv.*run/i, '  the message says argv belongs to run' );

put( 'argvbadf.form', <<'FORM' );
title { argv on exec }
field {
  id    = X
  len   = 4
  type  = STRING
  label = X
}
action { exec(argv): echo hi }
FORM
( $o, $rc ) = check('argvbadf');
isnt( $rc, 0, '-k: exec(argv) in a form action is flagged' );

done_testing();
