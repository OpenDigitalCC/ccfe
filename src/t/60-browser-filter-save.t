#!/usr/bin/perl
#
# The output browser: the `filter` of a run: action, and the safe save.
#
# filter:  a menu item (or a form) names a filter; the captured stdout is passed
#   through it and the table is shown, the raw output one key (v) away.  A
#   failing filter shows the raw output and says why.  The exit status shown is
#   the command's, never the filter's.  Under -R an external filter must pass
#   the allowlist; the built-in json always may.
#
# save:  the file is created O_EXCL|O_NOFOLLOW, mode 0600; a symlink at the name
#   is never written through (what it points at stays untouched); an existing
#   name is replaced only after asking.  Under -R the user types a plain file
#   name and it lands in a fixed per-user directory; the script save is gone.
#
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/lib";
use File::Temp qw(tempdir);
use Test::More;

my $src = "$Bin/..";

use CCFE::Test::Pty;
use CCFE::Test::LogGate;
CCFE::Test::Pty->require_pty;
plan skip_all => 'Curses not installed' unless eval { require Curses; 1 };
plan skip_all => 'no installer'         unless -f "$src/install.sh";

my $F6   = "\e[17~";
my $DOWN = "\eOB";
my $HOME_KEY = "\eOH";

sub install_prefix {
    my $prefix = tempdir( CLEANUP => 1 );
    my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
    die "install failed: $log" unless $? == 0 && -x "$prefix/bin/ccfe";
    return $prefix;
}

sub put {
    my ( $file, $text, $append ) = @_;
    open( my $fh, $append ? '>>' : '>', $file ) or die "write $file: $!";
    print {$fh} $text;
    close $fh;
    return;
}

sub slurp {
    my ($file) = @_;
    open( my $fh, '<', $file ) or return;
    local $/ = undef;
    my $t = <$fh>;
    close $fh;
    return $t;
}

sub mode_of { return ( stat $_[0] )[2] & 07777 }

my $JSON = '[{"name":"web","state":"ok"},{"name":"database","state":"down"}]' . "\n";

# One single-item menu per scenario: the save file is named after the menu.
sub menus {
    my ( $prefix, $data ) = @_;
    my $objs = "$prefix/share/ccfe/objects/ccfe";
    my %item = (
        jm => [ "run:cat $data",                          'json' ],
        fm => [ "run:cat $data",                          q{sh -c 'echo boom >&2; exit 3'} ],
        sm => [ "run:cat $data; exit 5",                  'json' ],
        em => [ q{run:printf 'abc\n'},                    'tr a-z A-Z' ],
        pm => [ q{run:printf 'alpha\n'},                  undef ],
        nm => [ "run:cat $data",                          undef ],
        xm => [ "run:printf 'not json at all\\n'",        'json' ],
    );
    for my $name ( sort keys %item ) {
        my ( $action, $filter ) = @{ $item{$name} };
        my $f = defined $filter ? "  filter = $filter\n" : '';
        put( "$objs/$name.menu",
            "title { Browser $name }\nitem {\n  id = I\n  descr = run $name\n  action = $action\n$f}\n"
        );
    }
    put( "$objs/fjson.form", <<"FORM" );
title { Form filter }
field {
  id    = X
  len   = 4
  type  = STRING
  label = X
}
filter { json }
action { run:cat $data }
FORM
    return;
}

# Start ccfe on $name, press Enter on the item, return the pty once the output
# browser is up.
sub run_item {
    my ( $prefix, $name, @flags ) = @_;
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", @flags, $name );
    $p->pump(1.2);
    $p->send("\r");
    $p->pump(1.5);
    return $p;
}

sub quit {
    my ($p) = @_;
    $p->send("\e");
    $p->pump(0.2);
    $p->send("\e");
    $p->pump(0.2);
    return;
}

# ======================================================================
# Part 1: the filter, not restricted
# ======================================================================
my $prefix = install_prefix();
my $home   = tempdir( CLEANUP => 1 );
local $ENV{HOME}          = $home;
local $ENV{XDG_DATA_HOME} = "$home/xdg";
put( "$prefix/data.json", $JSON );
menus( $prefix, "$prefix/data.json" );

{
    my $p = run_item( $prefix, 'jm' );
    like( $p->screen, qr/-{4}\s*-{5}/, 'filter = json: the table rule is shown' );
    like( $p->screen, qr/database\s*down/, '  with the rows' );
    like( $p->screen, qr/Filtered by: json/, '  and a note says what filtered it' );
    like( $p->screen, qr/View/, '  and the key bar offers the view key' );

    $p->send('v');
    $p->pump(0.8);
    like( $p->screen, qr/Raw output, not filtered by: json/, 'v shows the raw output' );

    # Save, filtered view first (it is the one on screen after v again).
    $p->send('v');
    $p->pump(0.6);
    $p->send($F6);
    $p->pump(0.7);
    $p->send("\r");    # Simple
    $p->pump(0.7);
    like( $p->screen, qr/Select output to save/, 'save asks which view when a filter is active' );
    $p->send("\r");    # filtered (on screen -> offered first)
    $p->pump(0.7);
    $p->send("\r");    # default file name
    $p->pump(0.9);
    my $out = slurp("$home/jm.out");
    like( $out // '', qr/^name\s+state$/m, 'the filtered view was saved' );
    unlike( $out // '', qr/\[\{/, '  not the raw JSON' );
    is( mode_of("$home/jm.out"), 0600, '  with mode 0600' );

    # Save the raw view over it: asked first, then replaced.
    $p->send('v');
    $p->pump(0.6);
    $p->send($F6);
    $p->pump(0.7);
    $p->send("\r");
    $p->pump(0.7);
    $p->send("\r");    # raw (on screen -> first)
    $p->pump(0.7);
    $p->send("\r");    # default file name, which exists
    $p->pump(0.8);
    like( $p->screen, qr/Overwrite\?/, 'an existing name asks before overwriting' );
    $p->send($DOWN);
    $p->pump(0.3);
    $p->send("\r");    # Yes
    $p->pump(0.9);
    like( slurp("$home/jm.out") // '', qr/"name":"web"/, 'the raw view replaced the file' );
    is( mode_of("$home/jm.out"), 0600, '  still 0600' );
    quit($p);
}

{
    my $p = run_item( $prefix, 'fm' );
    like( $p->screen, qr/Filter failed, showing raw output/, 'a failing filter says so' );
    like( $p->screen, qr/exit status 3: boom/, '  naming the status and its message' );
    like( $p->screen, qr/ES=0/, '  and the status shown is the command\'s (0), not the filter\'s' );
    quit($p);
}
{
    my $p = run_item( $prefix, 'xm' );
    like( $p->screen, qr/Filter failed, showing raw output: invalid JSON/, 'built-in json on non-JSON: notice' );
    like( $p->screen, qr/not json at all/, '  and the raw output is still there' );
    quit($p);
}
{
    my $p = run_item( $prefix, 'sm' );
    like( $p->screen, qr/-{4}\s*-{5}/, 'the table is shown when the command fails' );
    like( $p->screen, qr/ES=5/, '  and the status is the command\'s (5)' );
    quit($p);
}
{
    my $p = run_item( $prefix, 'em' );
    like( $p->screen, qr/ABC/, 'an external filter (tr) shows its output' );
    like( $p->screen, qr/Filtered by: tr a-z A-Z/, '  and is named' );
    quit($p);
}
{
    my $p = run_item( $prefix, 'nm' );
    unlike( $p->screen, qr/View/, 'no filter: no view key' );
    unlike( $p->screen, qr/Filtered by|Raw output, not/, '  and no note' );
    quit($p);
}
{
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'fjson' );
    $p->pump(1.2);
    $p->send("\r");    # submit the form
    $p->pump(1.5);
    like( $p->screen, qr/Filtered by: json/, 'a form-level filter applies to its action' );
    like( $p->screen, qr/database\s*down/, '  with the table' );
    quit($p);
}

# ======================================================================
# Part 2: a symlink at the save name is never written through
# ======================================================================
{
    my $victim = "$home/victim.txt";
    put( $victim, "precious\n" );
    symlink( $victim, "$home/pm.out" ) or die "symlink: $!";

    my $p = run_item( $prefix, 'pm' );
    $p->send($F6);
    $p->pump(0.7);
    $p->send("\r");    # Simple
    $p->pump(0.7);
    $p->send("\r");    # default name = the symlink
    $p->pump(0.8);
    like( $p->screen, qr/Overwrite\?/, 'a symlink at the name is treated as existing' );
    $p->send("\r");    # No
    $p->pump(0.8);
    is( slurp($victim), "precious\n", 'declined: the link target is untouched' );
    ok( -l "$home/pm.out", '  and the link is still a link' );

    $p->send($F6);
    $p->pump(0.7);
    $p->send("\r");
    $p->pump(0.7);
    $p->send("\r");
    $p->pump(0.8);
    $p->send($DOWN);
    $p->pump(0.3);
    $p->send("\r");    # Yes
    $p->pump(0.9);
    is( slurp($victim), "precious\n", 'accepted: the link target is STILL untouched' );
    ok( !-l "$home/pm.out", '  the name is now a regular file' );
    like( slurp("$home/pm.out") // '', qr/alpha/, '  holding the output' );
    quit($p);
}

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log (filter, save)' );

# ======================================================================
# Part 3: restricted mode (-R)
# ======================================================================
{
    my $rprefix = install_prefix();
    put( "$rprefix/data.json", $JSON );
    menus( $rprefix, "$rprefix/data.json" );
    put( "$rprefix/etc/ccfe.conf", "\nglobal {\n  restricted_allow = cat\n  restricted_allow = printf\n}\n", 1 );
    my $objs = "$rprefix/share/ccfe/objects/ccfe";
    chmod 0755, $objs;
    my $rhome = tempdir( CLEANUP => 1 );
    local $ENV{HOME}          = $rhome;
    local $ENV{XDG_DATA_HOME} = "$rhome/xdg";

    # The built-in json is always allowed; tr is not on the allowlist.
    {
        my $p = run_item( $rprefix, 'jm', '-R' );
        like( $p->screen, qr/Filtered by: json/, '-R: the built-in json filter runs' );
        quit($p);
    }
    {
        my $p = run_item( $rprefix, 'em', '-R' );
        like( $p->screen, qr/Filter failed, showing raw output: tr: not allowed/,
            '-R: an external filter off the allowlist is refused, raw output shown' );
        unlike( $p->screen, qr/Filtered by: tr/, '  and nothing was filtered' );
        quit($p);
    }

    # Save: no script, plain names only, fixed directory.
    my $p = run_item( $rprefix, 'pm', '-R' );
    $p->send($F6);
    $p->pump(0.7);
    like( $p->screen, qr/Save only stdout/, '-R: the save picker is offered' );
    unlike( $p->screen, qr/executable shell script/, '  without the runnable-script save' );
    $p->send("\r");    # Simple
    $p->pump(0.7);
    like( $p->screen, qr/Save to file name\s*\S*\s*pm\.out/, '  the default is a bare file name' );
    unlike( $p->screen, qr/\Q$rhome\E/, '  not a path under HOME' );

    my $outside = tempdir( CLEANUP => 1 );
    for my $bad ( '../evil', "$outside/evil-abs", '.hidden', 'sub/dir' ) {
        $p->send($HOME_KEY);    # first typed character clears the field
        $p->send($bad);
        $p->send("\r");
        $p->pump(0.8);
        $p->send("\r");         # dismiss the message
        $p->pump(0.5);
        $p->send($F6);
        $p->pump(0.7);
        $p->send("\r");
        $p->pump(0.7);
    }
    like( $p->screen, qr/Use a plain file name/, '-R: a path, "..", or a dot-name is refused with a message' );
    ok( !-e "$rhome/evil" && !-e "$outside/evil-abs" && !-e "$rhome/.hidden" && !-e "$rhome/xdg/ccfe/saved/.hidden",
        '  and nothing was written' );
    ok( !-d "$rhome/xdg/ccfe/saved" || !glob("$rhome/xdg/ccfe/saved/*"),
        '  not even in the saved directory' );

    $p->send("\r");    # the default name, pm.out
    $p->pump(1.0);
    my $saved = "$rhome/xdg/ccfe/saved/pm.out";
    like( slurp($saved) // '', qr/alpha/, '-R: a bare name is saved in the fixed per-user directory' );
    is( mode_of($saved), 0600, '  mode 0600' );
    is( mode_of("$rhome/xdg/ccfe/saved"), 0700, '  directory mode 0700' );
    quit($p);

    CCFE::Test::LogGate->no_warnings( $rprefix, 'no Perl warnings in the ccfe log (restricted)' );
}

done_testing;
