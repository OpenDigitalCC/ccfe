# Packaging CCFE

CCFE is interpreted Perl that resolves its install paths at runtime from the
program's own location (see `MIGRATION.md`). Every package therefore stages a
**self-contained tree under `/usr/lib/ccfe`** using the upstream
`src/install.sh`, and adds a `/usr/bin/ccfe` symlink so it is on `PATH`. No
files are templated, so the same program works regardless of prefix.

Runtime dependencies are only **perl** (>= 5.36) and the **Curses** module
(`libcurses-perl` / `perl-Curses` / `perl-curses`); `Text::CharWidth` is an
optional extra for exact wide-character layout.

Every package follows the same layout:

- `/usr/lib/ccfe` holds the program tree; `ccfe`, `ccfe-build`, `ccfe-gen` and `ccfe-login`
  are symlinked into `/usr/bin`, and the man pages are on the `MANPATH`.
- The system config is a real config file at **`/etc/ccfe/ccfe.conf`**, which
  the package manager preserves across upgrades (deb conffile, rpm
  `%config(noreplace)`, apk's protected `/etc`, OpenWrt `conffiles`).
  `/usr/lib/ccfe/etc/ccfe.conf`, where `ccfe` looks, is a symlink to it.
- The version must agree across `ccfe.pl`, `debian/changelog`, the rpm spec,
  the APKBUILD, the OpenWrt Makefile, the module `$VERSION`s and the man page
  headers; `src/t/46-packaging.t` checks this.

## Debian / Ubuntu  (`debian/`, at the repo root)

Built and tested in this repo:

```sh
make deb                          # build + collect under dist/ (tracked in git)
sudo apt install ./dist/ccfe_<version>_all.deb
```

`make deb` runs `dpkg-buildpackage -b -us -uc` (which writes to the parent dir),
moves the `.deb` / `.buildinfo` / `.changes` into `dist/`, and cleans the
regenerated `debian/` build tree.  The built packages live in `dist/` so a
release carries its artifact.

(`build-essential` is not actually needed — CCFE compiles nothing — so add
`-d` to the `dpkg-buildpackage` line if `dpkg-checkbuilddeps` objects.)

## RHEL / Fedora / clones  (`packaging/rpm/ccfe.spec`)

```sh
rpmbuild -ba packaging/rpm/ccfe.spec   # needs rpm-build + a source tarball
```

## Alpine  (`packaging/alpine/APKBUILD`)

```sh
abuild -r                              # needs alpine-sdk
```

## OpenWrt  (`packaging/openwrt/Makefile`)

Built inside an OpenWrt buildroot or SDK; see `packaging/openwrt/README.md`.

## Build status

The Debian package and the RHEL/Fedora RPM are built in this repo (`make deb`,
`make rpm`; the results are kept in `dist/`). The Alpine and OpenWrt recipes
are **not built in the development environment** (no `abuild` or OpenWrt SDK
there); they mirror the other two.
