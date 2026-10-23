# dist/ — built release packages

Binary packages of the current release, built from this source tree:
`make deb` (runs `dpkg-buildpackage` and moves the `.deb` / `.buildinfo` /
`.changes` here) and `make rpm`. Only the current release is kept here;
each version's source is tagged (`git tag`), and its build is in the
history of this directory.

Install the current build with:

```sh
sudo apt install ./dist/ccfe_<version>_all.deb    # Debian, Ubuntu
sudo dnf install ./dist/ccfe-<version>-1.noarch.rpm # Fedora, RHEL
```

An older build can be taken from the commit that last held it, for
example 2.4:

```sh
git log --format=%h -1 -- dist/ccfe_2.4_all.deb     # the commit that removed it
git show <that-commit>^:dist/ccfe_2.4_all.deb > ccfe_2.4_all.deb
```
