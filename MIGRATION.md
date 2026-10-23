# Migrating from CCFE 1.x to 2.0

v2.0 reorganises where files live so that each kind of thing has one obvious
home. The `.menu` / `.form` / `.item` file formats are **unchanged** — only
the directories move. A fresh `install.sh` (or a package) lays everything out
correctly; this note is for upgrading an existing 1.x install and for anyone
who keeps personal menus.

## What moved

| Thing | 1.x location | 2.0 location |
|---|---|---|
| Perl program | `<prefix>/bin/ccfe` | unchanged |
| Perl modules | `<prefix>/lib/perl5/CCFE/` | unchanged |
| **System menus & forms** | `<prefix>/lib/ccfe/` | `<prefix>/share/ccfe/objects/ccfe/` |
| **Themes** | (doc samples) | `<prefix>/share/ccfe/themes/` |
| System config | `<prefix>/etc/ccfe.conf` | unchanged |
| **Per-user menus** | `~/.ccfe/<name>/` | `~/.local/share/ccfe/<name>/` (XDG) |
| **Per-user config** | `~/.ccfe/<name>.conf` | `~/.config/ccfe/<name>.conf` (XDG) |

`~/.ccfe/` is still searched as a **fallback**, so existing personal menus keep
working until you move them. `XDG_DATA_HOME` / `XDG_CONFIG_HOME` are honoured
if set.

## Steps

1. **Reinstall** over the same prefix (system menus/forms/themes land in the
   new `share/ccfe/` locations):

   ```sh
   cd src && sh install.sh -b -p "<prefix>"
   ```

2. **Move your personal menus and config** to the XDG dirs (optional — the
   `~/.ccfe/` fallback keeps them working meanwhile):

   ```sh
   mkdir -p ~/.local/share/ccfe ~/.config/ccfe
   mv ~/.ccfe/ccfe        ~/.local/share/ccfe/      # your menu tree(s)
   mv ~/.ccfe/*.conf      ~/.config/ccfe/           # your per-user config
   ```

3. **Plugins:** packaged plugins that discover the menu directory should read
   `OBJ_DIR` from `ccfe -c` (it falls back to the old `LIB_DIR` name for 1.x).
   The bundled `ccfe-plugin-sysmon/install.sh` shows the pattern.

## Compatibility notes

- `ccfe -c` now prints `OBJ_DIR` (menus/forms) and `THEME_DIR` in addition to
  `LIB_DIR`. `LIB_DIR` is retained for older plugin scripts.
- The `CCFE_OBJ_DIR` environment variable overrides the objects directory;
  the old `CCFE_LIB_DIR` is still honoured.
- **Paths are now resolved at runtime** from the program's own location, so
  the installed `ccfe` is byte-identical to the source and the whole install
  is **relocatable** — move the prefix and it still works. A split (FHS-style)
  layout is selected with environment variables:
  `CCFE_PREFIX`, `CCFE_ETC_DIR`, `CCFE_MSG_DIR`, `CCFE_LOG_DIR`,
  `CCFE_OBJ_DIR`, `CCFE_THEME_DIR` (e.g. `CCFE_ETC_DIR=/etc/ccfe`).
- Nothing about the `.menu` / `.form` / `.item` / `.conf` syntax changed.

# Migrating from CCFE 2.4 to 3.0

## Restricted mode

- A bare name in `restricted_allow` (for example `less`) now matches only a
  program found in a system directory of the restricted `PATH` (owned by root,
  not world-writable). It no longer matches by the basename of whatever path
  was typed: `./less` and `/tmp/x/less` are refused. To allow a program in
  another place, list its absolute path (`restricted_allow = /opt/tools/bin/x`);
  that exact path is then accepted.
- The restricted `PATH` no longer contains `$HOME/bin`, `.` or relative
  entries.
- `system:` / `exec:` under restricted mode never fall back to a shell: an
  empty or unparsable command, or one that cannot be executed, ends with status
  127.
- Restricted children get `LESSSECURE=1`; `SHELL`, `EDITOR`, `VISUAL` and
  `PAGER` are set to `/bin/false`, `/bin/false`, `/bin/false` and `cat`.
- Restricted mode (`restricted = yes`, or `ccfe -R`) now reads only **trusted**
  configuration files and menu/form object directories: owned by root (or by
  the owner of the installed program) and not writable by group or others,
  with every parent directory the same. Before, any file or directory the user
  could not currently write was accepted, which the user could arrange with
  `chmod`. The per-user locations (`~/.config/ccfe`, `~/.local/share/ccfe`,
  `~/.ccfe`) are no longer read at all under restricted mode. A restricted
  deployment must keep its config and objects in root-owned, non-group/world-
  writable directories.
- `-R` now stays on even if a trusted config file says `restricted = no`.
- Under restricted mode the directory overrides `CCFE_PREFIX`, `CCFE_ETC_DIR`,
  `CCFE_BIN_DIR`, `CCFE_LOG_DIR`, `CCFE_MSG_DIR`, `CCFE_OBJ_DIR`,
  `CCFE_THEME_DIR` and `CCFE_KEYMAP_DIR` are ignored. If the configuration (not
  `-R`) turns restricted mode on while any is set, ccfe restarts itself as
  `ccfe -R` with them removed.
- A configuration reload applies the same trust rules as start-up.

## Output filter

- A menu item may carry `filter = json` (or a command line) and a form a
  `filter { json }` block: the captured stdout of its `run:` action is
  filtered when the command ends. `json` is built in; the browser's `v` key
  switches to the raw output. Existing menus and forms are unaffected.

## Saving output

- A save from the output browser now creates the file with mode 0600 (before:
  0644; a saved script 0700, before 0755), never writes through a symlink, and
  asks before replacing an existing file.
- Under restricted mode the save takes a plain file name and writes it to
  `$XDG_DATA_HOME/ccfe/saved` (default `~/.local/share/ccfe/saved`); a path is
  refused. Before, any path the user could write was accepted.

## Message files

- Message files (`msg/<lang>/ccfe`) are read as data: each line is
  `ID = "text"`, with `\\`, `\"`, `\n` and `\t` as the only escapes. They are no
  longer evaluated as Perl, so `$` and `@` in a message are plain characters and
  a line carrying anything after the closing quote (other than a comment) is
  rejected. The shipped file is unchanged in meaning.
