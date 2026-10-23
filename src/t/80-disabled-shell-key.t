#!/usr/bin/perl
#
# A function that cannot work leaves the key bar.
#
# `user_shell = DISABLED` (or a value that is not a valid shell) takes the
# Shell label off the menu, form and output-browser key bars, at start-up and
# after a configuration reload; with a valid shell it is there.  The shell path
# is matched literally against /etc/shells: a path with regular-expression
# characters in it does not match another shell.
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
plan skip_all => 'no /bin/sh in /etc/shells'
  unless -r '/etc/shells' && grep { m{^/bin/sh\s*$} } do {
    open( my $fh, '<', '/etc/shells' ) or die;
    <$fh>;
  };

my $prefix = tempdir( CLEANUP => 1 );
my $log    = `cd "$src" && sh install.sh -b -p "$prefix" 2>&1`;
plan skip_all => "install failed: $log" unless $? == 0 && -x "$prefix/bin/ccfe";

my $conf = "$prefix/etc/ccfe.conf";
my $objs = "$prefix/share/ccfe/objects/ccfe";

sub put {
    my ( $file, $text ) = @_;
    open( my $fh, '>', $file ) or die "write $file: $!";
    print {$fh} $text;
    close $fh;
    return;
}

my $orig = do { local ( @ARGV, $/ ) = $conf; <> };

sub set_shell {
    my ($value) = @_;
    put( $conf, $orig . "\nglobal {\n  user_shell = $value\n}\n" );
    return;
}

put( "$objs/keybar.menu", <<'MENU' );
title { Key bar }
item {
  id     = SHOW
  descr  = Show output
  action = run:echo BROWSER-OUT
}
item {
  id     = FORM
  descr  = A form
  action = form:keyform
}
item {
  id     = RELOAD
  descr  = Reload
  action = reload:
}
MENU
put( "$objs/keyform.form", <<'FORM' );
title { Key form }
field {
  id    = X
  label = XLABEL
  len   = 10
}
action { run:true }
FORM

my $SHELL = qr/F7Shell/;

# The three screens of one run: menu, output browser, form.
sub bars {
    my ($pre) = @_;
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'keybar' );
    $p->pump(1.2);
    my %s;
    $pre->($p) if $pre;
    $s{menu} = $p->screen;
    my $mark = length $p->screen;
    $p->send("\eOB");    # FORM
    $p->pump(0.3);
    $p->send("\r");
    $p->pump(0.9);
    $s{form_only} = substr( $p->screen, $mark );
    $p->send("\e");
    $p->pump(0.4);
    $p->send("\eOA");    # SHOW
    $p->pump(0.3);
    $mark = length $p->screen;
    $p->send("\r");
    $p->pump(1.0);
    $s{browser} = substr( $p->screen, $mark );
    $p->send("\e");
    $p->pump(0.3);
    $p->send("\e");
    $p->pump(0.3);
    return \%s;
}

# Force a full repaint (a resize) and return only what it drew: the incremental
# updates curses sends after a reload cannot show a label that went away.
my $wide = 80;

sub repaint {
    my ($p) = @_;
    my $mark = length $p->screen;
    $wide = $wide == 80 ? 79 : 80;
    $p->resize( $wide, 24 );
    $p->pump(0.9);
    return substr( $p->screen, $mark );
}

# ---- a valid shell: the key is there everywhere ---------------------------
set_shell('/bin/sh');
{
    my $s = bars();
    like( $s->{menu},    $SHELL, 'valid shell: the menu bar has Shell' );
    like( $s->{form_only}, $SHELL, '  the form bar has Shell' );
    like( $s->{browser}, $SHELL, '  the output browser bar has Shell' );
}

# ---- DISABLED: gone from all three ----------------------------------------
set_shell('DISABLED');
{
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'keybar' );
    $p->pump(1.2);
    my $menu = $p->screen;
    unlike( $menu, $SHELL, 'user_shell = DISABLED: the menu bar has no Shell' );
    like( $menu, qr/F4Back/, '  the rest of the bar is still there' );

    my $mark = length $p->screen;
    $p->send("\e[18~");    # F7 does nothing harmful
    $p->pump(0.6);
    $p->send(" ");         # (dismisses the message, if one is shown)
    $p->pump(0.4);
    $p->send("\eOB");      # FORM
    $p->pump(0.3);
    $p->send("\r");
    $p->pump(0.9);
    my $form = substr( $p->screen, $mark );
    like( $form, qr/XLABEL/, '  F7 did nothing: the form opens as usual' );
    unlike( $form, $SHELL, '  the form bar has no Shell' );
    $p->send("\e");
    $p->pump(0.4);
    $p->send("\eOA");      # SHOW
    $p->pump(0.3);
    $mark = length $p->screen;
    $p->send("\r");
    $p->pump(1.0);
    my $out = substr( $p->screen, $mark );
    like( $out, qr/BROWSER-OUT/, '  the output browser opens' );
    unlike( $out, $SHELL, '  the output browser bar has no Shell' );
    $p->send("\e") for 1 .. 3;
    $p->pump(0.5);
}

# ---- not a valid shell, and a path with regex characters in it -------------
set_shell('/bin/notashell');
unlike( bars()->{menu}, $SHELL, 'a user_shell that is not a valid shell: no Shell' );

# /bin/s. would match /bin/sh if the path were a pattern.
set_shell('/bin/s.');
unlike( bars()->{menu}, $SHELL, 'regex characters in user_shell are literal: no Shell' );

# ---- reload re-decides the bar ----------------------------------------------
set_shell('/bin/sh');
{
    my $p = CCFE::Test::Pty->spawn( 80, 24, "$prefix/bin/ccfe", 'keybar' );
    $p->pump(1.2);
    like( $p->screen, $SHELL, 'before the reload: Shell is on the bar' );

    set_shell('DISABLED');
    $p->send("\eOB");
    $p->pump(0.3);
    $p->send("\eOB");    # RELOAD
    $p->pump(0.3);
    $p->send("\r");
    $p->pump(0.8);
    $p->send(" ");
    $p->pump(0.8);
    my $now = repaint($p);
    like( $now, qr/F4Back/, '  (the bar was repainted)' );
    unlike( $now, $SHELL,
        'after a reload that disables the shell: Shell leaves the bar' );

    set_shell('/bin/sh');
    $p->send("\eOB");    # the reload put the cursor back on the first item
    $p->pump(0.3);
    $p->send("\eOB");    # RELOAD
    $p->pump(0.3);
    $p->send("\r");
    $p->pump(0.8);
    $p->send(" ");
    $p->pump(0.8);
    like( repaint($p), $SHELL,
        '  and a reload that enables it again brings it back' );
    $p->send("\e") for 1 .. 3;
    $p->pump(0.5);
}

CCFE::Test::LogGate->no_warnings( $prefix, 'no Perl warnings in the ccfe log' );

done_testing();
