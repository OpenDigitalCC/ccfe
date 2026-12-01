# perl-ccfe

**Applies:** rules/perl.md, rules/bash.md, rules/tests.md, rules/git.md, rules/packaging-debian.md, rules/markdown.md, rules/release-workflow.md, rules/nonfunctional-close.md

CCFE, the Curses Command Front-end: menus and forms that run remembered
commands, in Perl with `libcurses-perl`, and `ccfe-web`, which serves the
same menus and forms as a web page. Origin `OpenDigitalCC/ccfe`. The host-wide
conventions are in `/srv/projects/AGENTS.md`; the rule documents above are in
`/srv/projects/rules/`. Where this file and a rule document disagree, this
file wins.

## Layout

- `src/ccfe.pl` — the program. One long file with its own lint profile
  (`.perlcriticrc-ccfe`); new logic goes into a module where it can.
- `src/lib/CCFE/` — the modules, held to perlcritic severity 3. Pure modules
  (parsers, rules) have no terminal in them; `src/lib/CCFE/README.md` says how
  to add one.
- `src/tools/` — `ccfe-build` and `ccfe-login` (POSIX sh), `ccfe-gen` and
  `ccfe-web` (Perl).
- `src/web/` — the page `ccfe-web` serves (HTML, CSS, JavaScript; no build
  step, no outside files).
- `src/t/` — the tests; helpers in `src/t/lib/CCFE/Test/`.
- `src/man/` — man pages; `src/msg/` — message files; `src/*.menu`,
  `src/*.d` — the shipped menus and forms.
- `debian/`, `packaging/{rpm,alpine,openwrt}` — package recipes.
- `dist/` — the built packages of the current release only, tracked in git.
- `docs/history/` — finished planning documents; `docs/WEB-LIFT-SPEC.md` — a
  design held in reserve.
- `inbox/` — briefs from other sessions (ignored by git); `inbox/archive/`
  when done. `tmp/` — scratch (ignored by git).

## The gate

`make check` is the one check: the tests with `CCFE_REQUIRE_PTY=1`,
perlcritic, perltidy and shellcheck. There is no hosted CI. Run it before
every commit that is handed over, and say so with its result.

- Under `make check` a test that would skip fails instead (no
  pseudo-terminal, no Curses, a failed install, a missing tool). This is
  stricter than `rules/perl.md`, which lets a test skip for missing
  infrastructure, and it is deliberate: a green gate never means "skipped
  quietly". A new test that needs a package adds it to the list in the Tests
  section of `README.MD`.
- `make tidy` reformats in place and leaves `.bak` files, also in
  subdirectories of `src/lib/CCFE/`; remove them before committing.
- A new test file needs its executable bit.
- A new tool under `src/tools/` goes into the Makefile lists (critic, tidy,
  and out of shellcheck if it is Perl), `src/install.sh`, and every package
  recipe; `src/t/46-packaging.t` checks each of those.

## Versions and releases

One version, everywhere: `$VERSION` in `src/ccfe.pl`, every module, every man
page header, `debian/changelog`, the rpm spec, the APKBUILD and the OpenWrt
Makefile. `src/t/46-packaging.t` holds them together. The git history is the
changelog; `MIGRATION.md` lists what a user changes when upgrading.

`make deb` and `make rpm` build into `dist/`. A release replaces the previous
packages there. Tags are `vX.Y`; the owner tags and pushes.

## How the two faces fit together

There is one program. `ccfe-web` starts `ccfe` on a pseudo-terminal
(`CCFE::Pty`) and names a descriptor in `CCFE_MIRROR_FD`; each screen loop in
`ccfe.pl` then describes itself as a line of JSON (`CCFE::Mirror`) and may be
sent a command in place of keys (choose an item, set fields). The page draws
that description. A change to a screen in `ccfe.pl` therefore has two parts:
the curses drawing and the description published beside it.

`src/t/91-web.t` drives a real install end to end; extend it when a screen
gains or loses something.

## What cannot be tested here

- Anything that needs root: `ccfe-web` started by root (the change of
  account), `ccfe-build install-instance --system`. Say so in the hand-over;
  the owner checks these by hand.
- A successful system login: no agent account knows a password.

## Working rules particular to this project

- Agents do not push. Work on a `claude/<name>` branch off `main`; the owner
  reviews, merges and pushes. A branch that is checked out in the working
  tree cannot be merged by the owner's tooling: leave the tree on `main` when
  handing over.
- Commits end with `Assisted-by: Claude:<model-id>`, never `Co-Authored-By`.
- Dependencies are Debian packages. `ccfe` itself needs Perl and
  `libcurses-perl` only; anything `ccfe-web` adds is loaded when used and is
  a Recommends. JavaScript libraries come from Debian packages
  (`libjs-xterm`), never vendored or fetched.
- Restricted mode (`-R`) is a security boundary. A change near it
  (`CCFE::Restrict`, `spawn_plan`, the trusted-directory checks) needs a test
  that fails without the change.
- Documentation examples use generic names, never a client's or a host's.
