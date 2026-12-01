#!/usr/bin/perl
#
# Packaging consistency, checked from the tree (no root, no network, no build
# tools): the version is the same everywhere it is written, every shipped tool
# is linked onto PATH by each recipe, the system config is declared as a real
# config file at the same path in each recipe, and the repo URL is the real one.
#
use strict;
use warnings;
use FindBin qw($Bin);
use File::Spec;
use Test::More;

my $root = File::Spec->catdir( $Bin, '..', '..' );

sub slurp {
    my ($rel) = @_;
    my $f = "$root/$rel";
    open( my $fh, '<', $f ) or BAIL_OUT("cannot read $f: $!");
    local $/;
    return scalar <$fh>;
}

# ---- version: one value, everywhere -------------------------------------

my ($code) = slurp('src/ccfe.pl') =~ /^\$VERSION\s*=\s*'([^']+)'/m;
ok( defined $code, 'ccfe.pl declares $VERSION' ) or BAIL_OUT('no version');

my ($deb) = slurp('debian/changelog') =~ /\A\S+ \(([^)]+)\)/;
is( $deb, $code, 'debian/changelog top entry == ccfe.pl' );

my ($rpm) = slurp('packaging/rpm/ccfe.spec') =~ /^Version:\s*(\S+)/m;
is( $rpm, $code, 'rpm spec Version == ccfe.pl' );

my ($apk) = slurp('packaging/alpine/APKBUILD') =~ /^pkgver=(\S+)/m;
is( $apk, $code, 'APKBUILD pkgver == ccfe.pl' );

my ($owrt) = slurp('packaging/openwrt/Makefile') =~ /^PKG_VERSION:=(\S+)/m;
is( $owrt, $code, 'OpenWrt PKG_VERSION == ccfe.pl' );

for my $pm ( sort glob("$root/src/lib/CCFE/*.pm") ) {
    ( my $rel = $pm ) =~ s{^\Q$root\E/}{};
    my ($v) = do { local ( @ARGV, $/ ) = $pm; <> } =~ /^our \$VERSION\s*=\s*'([^']+)'/m;
    is( $v, $code, "$rel \$VERSION == ccfe.pl" );
}

for my $man ( sort glob("$root/src/man/*.[0-9]") ) {
    ( my $rel = $man ) =~ s{^\Q$root\E/}{};
    my ($v) = do { local ( @ARGV, $/ ) = $man; <> } =~ /^\.TH\s.*"ccfe ([^"]+)"/m;
    is( $v, $code, "$rel .TH version == ccfe.pl" );
}

# Every released Debian version has an rpm changelog entry.
my @debvers = slurp('debian/changelog') =~ /^ccfe \(([^)]+)\) /mg;
my $spec    = slurp('packaging/rpm/ccfe.spec');
for my $v (@debvers) {
    like( $spec, qr/^\* .* - \Q$v\E-\d+$/m, "rpm changelog has an entry for $v" );
}

# ---- every tool is on PATH ----------------------------------------------

my @tools = map { m{([^/]+)$} } sort glob("$root/src/tools/*");
cmp_ok( scalar @tools, '>=', 2, 'found the shipped tools' );

my $links = slurp('debian/ccfe.links');
my $apkb  = slurp('packaging/alpine/APKBUILD');
my $owmk  = slurp('packaging/openwrt/Makefile');

# The spec's sections, so a %files line cannot pass by sitting in %install
# (where rpm would run it as a command).
my ($install) = $spec =~ /^%install\n(.*?)^%files\n/ms;
my ($files)   = $spec =~ /^%files\n(.*?)^%changelog\n/ms;
ok( defined $install && defined $files, 'rpm spec has %install and %files sections' );
$install //= '';
$files   //= '';
unlike( $install, qr{^%\{_bindir\}/}m, 'rpm %install holds no bare %files path' );
for my $t ( 'ccfe', @tools ) {
    like( $links, qr{^usr/lib/ccfe/bin/\Q$t\E usr/bin/\Q$t\E$}m, "deb links $t onto PATH" );
    like( $install, qr{^ln -sf \.\./lib/ccfe/bin/\Q$t\E %\{buildroot\}%\{_bindir\}/\Q$t\E$}m,
        "rpm links $t onto PATH" );
    like( $files, qr{^%\{_bindir\}/\Q$t\E$}m, "rpm %files lists $t" );
    like( $apkb, qr{ln -sf \.\./lib/ccfe/bin/\Q$t\E "\$pkgdir"/usr/bin/\Q$t\E}, "apk links $t onto PATH" );
    like( $owmk, qr{\$\(LN\) \.\./lib/ccfe/bin/\Q$t\E \$\(1\)/usr/bin/\Q$t\E}, "OpenWrt links $t onto PATH" );
}

# ---- the system config is a real config file, same path everywhere -------

my $conf  = '/etc/ccfe/ccfe.conf';
my $rules = slurp('debian/rules');
like( $rules, qr{etc/ccfe/ccfe\.conf}, 'deb installs the config under /etc/ccfe (dh makes it a conffile)' );
like( $spec,  qr{^%config\(noreplace\) \Q$conf\E$}m, 'rpm declares it %config(noreplace)' );
like( $apkb,  qr{\Q$conf\E}, 'apk installs it at the same path (apk protects /etc)' );
like( $owmk,  qr{^define Package/ccfe/conffiles\n\Q$conf\E$}m, 'OpenWrt declares it in conffiles' );

# ccfe.pl still reads <prefix>/etc/ccfe.conf, so each recipe leaves a symlink there.
like( $rules, qr{ln -s.*\Q$conf\E}, 'deb leaves a symlink from the program tree' );
like( $spec,  qr{^ln -sf \Q$conf\E }m, 'rpm leaves a symlink from the program tree' );
like( $apkb,  qr{ln -sf \Q$conf\E }, 'apk leaves a symlink from the program tree' );
like( $owmk,  qr{\$\(LN\) \Q$conf\E }, 'OpenWrt leaves a symlink from the program tree' );

# ---- man pages reach the MANPATH in the rpm as well as the deb -----------

for my $m (qw(man1/ccfe.1 man1/ccfe-gen.1 man1/ccfe-web.1 man5/ccfe.conf.5 man5/ccfe_form.5 man5/ccfe_menu.5 man5/ccfe_help.5)) {
    like( $links, qr{^usr/lib/ccfe/man/\Q$m\E usr/share/man/\Q$m\E$}m, "deb links $m" );
    like( $spec, qr{\Q$m\E}, "rpm provides $m" );
}

# ---- Text::CharWidth is a weak dependency everywhere ---------------------

like( slurp('debian/control'), qr/^Recommends:.*libtext-charwidth-perl/m, 'deb recommends Text::CharWidth' );
like( $spec, qr/^(?:Recommends|Suggests):\s*perl\(Text::CharWidth\)/m, 'rpm weakly depends on Text::CharWidth' );
like( $apkb, qr/perl-text-charwidth/, 'apk mentions Text::CharWidth' );

# ---- the repo URL is the real one ----------------------------------------

for my $f (qw(debian/copyright packaging/rpm/ccfe.spec packaging/alpine/APKBUILD packaging/openwrt/Makefile)) {
    my $t = slurp($f);
    unlike( $t, qr/OpusVL/, "$f has no stale OpusVL URL" );
    like( $t, qr{github\.com/OpenDigitalCC/ccfe}, "$f names OpenDigitalCC/ccfe" );
}

done_testing;
