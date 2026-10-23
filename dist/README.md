# dist/ — built release packages

Binary packages built from this source tree, tracked in git so a tagged
release carries its artifact.  Produced by `make deb` (which runs
`dpkg-buildpackage` and moves the `.deb` / `.buildinfo` / `.changes` here).

Install a build with, e.g. (pick the version you want from `ls dist/*.deb`):

```sh
sudo apt install ./dist/ccfe_<version>_all.deb
```

Older builds stay here as the record of each release.
