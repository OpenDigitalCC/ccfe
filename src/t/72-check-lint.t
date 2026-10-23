#!/usr/bin/perl
#
# `ccfe -k` catches mistakes the parsers let through: an item or form with no
# action, an item with no description, an unknown verb or verb option, a list
# field whose source is unknown, an empty title, a one-line `item { id=A ... }`
# written in the form the README once showed.  Errors carry FILE:LINE and exit
# non-zero; warnings (the quoting checks) fail only under -W / --strict.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/lib";
use CCFE::Test::Env;    # hermetic HOME, strict skips
use File::Temp qw(tempdir);
use Test::More;

my $src = "$Bin/..";

plan skip_all => 'Curses (libcurses-perl) not installed'
  unless eval { require Curses; 1 };
plan skip_all => "no installer at $src/install.sh" unless -f "$src/install.sh";

my $prefix = tempdir( CLEANUP => 1 );
my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install.sh failed: $log" unless $? == 0 && -x "$prefix/bin/ccfe";

my $bin  = "$prefix/bin/ccfe";
my $objs = "$prefix/objs";
mkdir $objs or die "mkdir $objs: $!";

# A hermetic HOME so nothing of the real user's is read or written.
my $home = "$prefix/home";
mkdir $home or die "mkdir $home: $!";
$ENV{HOME}            = $home;
$ENV{XDG_CONFIG_HOME} = "$home/.config";
$ENV{XDG_DATA_HOME}   = "$home/.local/share";
$ENV{XDG_STATE_HOME}  = "$home/.local/state";

sub put {
    my ( $name, $text ) = @_;
    open( my $fh, '>', "$objs/$name" ) or die "write $name: $!";
    print {$fh} $text;
    close($fh);
}

# (output, exit code) of `ccfe [FLAGS] -l OBJS -k NAME`, stderr included.
sub check {
    my ( $name, @flags ) = @_;
    my $out = `"$bin" @flags -l "$objs" -k "$name" 2>&1`;
    return ( $out, $? >> 8 );
}

# A good menu and form to hold the others against.
put( 'good.menu', <<'M' );
title {
  Good
}
item {
  id     = A
  descr  = List the directory
  action = run:ls
}
M
put( 'goodf.form', <<'F' );
title {
  Good form
}
field {
  id    = X
  len   = 10
  type  = STRING
  label = X
}
action { run:echo %{X} }
F
my ( $o, $rc ) = check('good');
is( $rc, 0, 'a good menu: exit 0' );
like( $o, qr/^OK: menu "good" -- title "Good", 1 item\(s\)$/m,
    '  and the OK line keeps its format' );
( $o, $rc ) = check('goodf');
is( $rc, 0, 'a good form: exit 0' );
like( $o, qr/^OK: form "goodf" -- title "Good form", 1 field\(s\)$/m,
    '  and the OK line keeps its format' );

# --- menus -----------------------------------------------------------------
put( 'noact.menu', <<'M' );
title {
  No action
}
item {
  id     = A
  descr  = Fine
  action = run:ls
}
item {
  id     = B
  descr  = Nothing to run
}
M
( $o, $rc ) = check('noact');
is( $rc, 1, 'an item with no action: exit 1' );
like( $o, qr/^ERROR: menu "noact": \S*noact\.menu:9: item "B": no action$/m,
    '  names the file, the line of the item and its id' );

put( 'nodescr.menu', <<'M' );
title {
  No description
}
item {
  id     = A
  action = run:ls
}
M
( $o, $rc ) = check('nodescr');
is( $rc, 1, 'an item with no description: exit 1' );
like( $o, qr/nodescr\.menu:4: item "A": no description/,
    '  reports it at the item' );

put( 'badverb.menu', <<'M' );
title {
  Bad verb
}
item {
  id     = A
  descr  = Typo
  action = rnu(cnofirm):ls
}
M
( $o, $rc ) = check('badverb');
is( $rc, 1, 'an unknown verb: exit 1' );
like( $o, qr/badverb\.menu:7: item "A": unknown verb "rnu"/,
    '  names the verb and the action line' );

put( 'badopt.menu', <<'M' );
title {
  Bad option
}
item {
  id     = A
  descr  = Typo
  action = run(cnofirm):ls
}
M
( $o, $rc ) = check('badopt');
is( $rc, 1, 'an unknown verb option: exit 1' );
like( $o, qr/badopt\.menu:7: item "A": unknown option "cnofirm" for verb "run"/,
    '  names the option and the verb' );

put( 'optverb.menu', <<'M' );
title {
  Option on the wrong verb
}
item {
  id     = A
  descr  = wait_key belongs to system
  action = run(wait_key):ls
}
M
( $o, $rc ) = check('optverb');
is( $rc, 1, 'an option the verb does not take: exit 1' );
like( $o, qr/the wait_key option applies to system only/, "  wait_key on run" );

put( 'argvverb.menu', <<'M' );
title {
  argv on system
}
item {
  id     = A
  descr  = argv is for run
  action = system(argv):ls
}
M
( $o, $rc ) = check('argvverb');
is( $rc, 1, 'argv on a verb other than run: exit 1' );
like( $o, qr/the argv option applies to run only/, '  and says so' );

put( 'noarg.menu', <<'M' );
title {
  Empty argument
}
item {
  id     = A
  descr  = Runs nothing
  action = run:
}
M
( $o, $rc ) = check('noarg');
is( $rc, 1, 'a run: with nothing to run: exit 1' );
like( $o, qr/item "A": verb "run" needs an argument/, '  says what is missing' );

put( 'oneline.menu', <<'M' );
title { My tools }
item { id=DISK  descr=Disk usage          action=run:df -h }
item { id=LOGS  descr=Tail the syslog      action=run:tail -n 200 /var/log/syslog }
M
( $o, $rc ) = check('oneline');
is( $rc, 1, 'the one-line item form the README once showed: exit 1' );
like( $o, qr/oneline\.menu:2: item .*: no description/, '  caught at the item' );

put( 'notitle.menu', <<'M' );
title {
}
item {
  id     = A
  descr  = Fine
  action = run:ls
}
M
( $o, $rc ) = check('notitle');
is( $rc, 1, 'an empty menu title: exit 1' );
like( $o, qr/notitle\.menu:1: empty title/, '  reported at the title' );

put( 'reloadform.form', <<'F' );
title {
  A form cannot reload
}
field {
  id    = X
  len   = 10
  type  = STRING
  label = X
}
action { reload: }
F
( $o, $rc ) = check('reloadform');
is( $rc, 1, 'a menu-only verb in a form: exit 1' );
like( $o, qr/verb "reload" does not apply in a form/, '  says so' );

# --- forms -----------------------------------------------------------------
put( 'noaction.form', <<'F' );
title {
  No action
}
field {
  id    = X
  len   = 10
  type  = STRING
  label = X
}
F
( $o, $rc ) = check('noaction');
is( $rc, 1, 'a form with no action: exit 1' );
like( $o, qr/^ERROR: form "noaction": \S*noaction\.form:\d+: form has no action$|^ERROR: form "noaction": \S*noaction\.form: form has no action$/m,
    '  reports it against the form file' );

put( 'formverb.form', <<'F' );
title {
  Bad verb
}
field {
  id    = X
  len   = 10
  type  = STRING
  label = X
}
action { rnu(confirm):echo %{X} }
F
( $o, $rc ) = check('formverb');
is( $rc, 1, 'a form action with an unknown verb: exit 1' );
like( $o, qr/formverb\.form:\d+: unknown verb "rnu"/, '  reports it' );

put( 'notitlef.form', <<'F' );
field {
  id    = X
  len   = 10
  type  = STRING
  label = X
}
action { run:echo %{X} }
F
( $o, $rc ) = check('notitlef');
is( $rc, 1, 'a form with no title: exit 1' );
like( $o, qr/notitlef\.form.*empty title/, '  reports the title' );

put( 'badlist.form', <<'F' );
title {
  Bad list source
}
field {
  id       = X
  len      = 10
  type     = STRING
  label    = X
  list_cmd = cmd:single-val:ls
}
action { run:echo %{X} }
F
( $o, $rc ) = check('badlist');
is( $rc, 1, 'a list field with an unknown source: exit 1' );
like( $o, qr/badlist\.form:9: field "X": list_cmd source "cmd" is unknown/,
    '  names the source and the line of the list_cmd' );

put( 'badlisttype.form', <<'F' );
title {
  Bad list type
}
field {
  id       = X
  len      = 10
  type     = STRING
  label    = X
  list_cmd = command:single_val:ls
}
action { run:echo %{X} }
F
( $o, $rc ) = check('badlisttype');
is( $rc, 1, 'a list field with an unknown list type: exit 1' );
like( $o, qr/list_cmd type "single_val" is unknown/, '  names the type' );

put( 'goodlist.form', <<'F' );
title {
  Good list sources
}
field {
  id       = X
  len      = 10
  type     = STRING
  label    = X
  list_cmd = command:single-val:ls
}
field {
  id       = Y
  len      = 10
  type     = STRING
  label    = Y
  list_cmd = const:multi-val:"a one","b two"
}
field {
  id       = Z
  len      = 10
  type     = STRING
  label    = Z
  list_cmd = json(value=name):single-val:echo '[]'
}
field {
  id       = F
  len      = 3
  type     = BOOLEAN
  label    = F
}
action { run:echo %{X} }
F
( $o, $rc ) = check('goodlist');
is( $rc, 0, 'command:, const:, json(...) and boolean list fields are fine' )
  or diag $o;

# several mistakes: all of them are listed
put( 'many.menu', <<'M' );
title {
}
item {
  id     = A
  action = rnu:ls
}
M
( $o, $rc ) = check('many');
is( $rc, 1, 'several mistakes: exit 1' );
my @errs = $o =~ /^ERROR:/mg;
cmp_ok( scalar(@errs), '>=', 3, '  every one is listed, not just the first' );

# --- warnings and -W ---------------------------------------------------------
put( 'warn.form', <<'F' );
title {
  Quoted twice
}
field {
  id    = X
  len   = 10
  type  = STRING
  label = X
}
action { run:echo '%{X}' }
F
( $o, $rc ) = check('warn');
is( $rc, 0, 'a quoting warning alone: exit 0 without -W' );
like( $o, qr/^WARNING: form "warn": \S*warn\.form:\d+:/m, '  the WARNING is printed' );
like( $o, qr/^OK: form "warn"/m, '  and the OK line' );
( $o, $rc ) = check( 'warn', '-W' );
is( $rc, 1, '-W: the same warning makes the check fail' );
like( $o, qr/^WARNING: form "warn"/m, '  the WARNING is still shown' );
unlike( $o, qr/^OK:/m, '  and there is no OK line' );
( $o, $rc ) = check( 'warn', '--strict' );
is( $rc, 1, '--strict is the long form of -W' );
( $o, $rc ) = check( 'good', '-W' );
is( $rc, 0, '-W on a clean object: exit 0' );

( $o, $rc ) = check('does_not_exist_xyz');
is( $rc, 2, 'a name that is not on the path still exits 2' );

done_testing;
