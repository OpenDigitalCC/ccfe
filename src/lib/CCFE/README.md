# `CCFE::*` — the extracted modules

This directory holds the parts of CCFE that have been lifted out of the single
`src/ccfe.pl` program into small, focused modules. It is the result of the M7
de-globalisation work (see `docs/history/REFACTOR.md` and `docs/history/ROADMAP.md` at the repo root).

## Why these exist

`ccfe.pl` is a large, legacy, intentionally un-`strict` Perl/Curses program. It
stays that way on purpose — it is the interactive shell that owns the terminal,
the windows, the event loops and all the side effects. What has been pulled out
here is the opposite: the **pure functional core** — the parsing and geometry
that take data in and give data back with *no terminal, no globals and no I/O*.

That split buys two things:

- **Testability.** A pure function can be unit-tested without a pty or curses
  (`t/13`–`t/18`, `t/25` exercise these directly). The interactive paths are
  covered separately by the pty harness (`t/lib/CCFE/Test/Pty.pm`).
- **De-duplication.** Several of these were the same logic written out at two or
  three call sites in `ccfe.pl` (e.g. the form geometry used by both initial
  layout and resize). The module is now the single home; `ccfe.pl` calls it.

New code here targets modern Perl: every module is `use v5.36` (strict,
warnings, subroutine signatures, `say`), so the legacy main program does not
constrain the style of freshly written code.

## Module map

| Module | What it is | `ccfe.pl` caller |
|--------|------------|------------------|
| `Context.pm`  | The run-state container: one unblessed `{ cfg, state }` hashref threaded through the screen subs instead of package globals. | built at startup, passed everywhere as `$ctx` |
| `Config.pm`   | Pure tokenizer that walks a `.conf` into its `SECTION { ... }` blocks in file order. | `load_config` |
| `MenuFile.pm` | Pure parser: `.menu`/`.item` text → menu/items data structure. | `load_menu` |
| `FormFile.pm` | Pure parser: `.form` text → form/fields data structure. | `load_form` |
| `Action.pm`   | Pure parser for an action string `VERB[(opts)]:ARGS`. | `do_menu` / `do_form` dispatch |
| `Lint.pm`     | Structure checks for a parsed menu or form (no action, no description, empty title, unknown verb/option via the table in `Action.pm`, unknown list source) and the file:line locator. | `check_shortcut` (`ccfe -k`) |
| `Subst.pm`    | Pure `%{...}` substitution: one pass over a template (values are never re-scanned), the field value formatter (option / quote / BOOLEAN / ignore_unchgd), word-wise substitution for form calls and the `CCFE_FIELD_*` environment export. | form action, form call, `list_cmd` and `init` |
| `ListJSON.pm` | Pure `json(...)` list_cmd source: head parser and JSON-to-list-entries conversion (value/descr keys, dotted path). | `form_value_list` and `FormFile` (`-k`) |
| `Layout.pm`   | Pure form geometry: value-column placement and page-break arithmetic. | `do_form` initial layout and `resize_form` |
| `Capture.pm`  | Pure child-output handling: line assembly from stream chunks and wait-status decoding (128+N for signals). | `capture_output`, `exec_command` and `set_child_status` |
| `Filter.pm`   | Pure output filter for `run:` actions: the built-in `json` (table / `key: value` lines) and external commands run without a shell, with a restricted-mode resolver hook. | `run_browse` |
| `SaveFile.pm` | Pure symlink-safe save: O_EXCL and O_NOFOLLOW, mode 0600, overwrite by temp file + rename, restricted file-name rules and the fixed saved directory. | `browser_save` |
| `Restrict.pm` | Pure restricted-/kiosk-mode policy: which verbs and the shell escape are refused, command resolution against the allowlist, which files and directories are trusted, env hardening and shell quoting. | the `restricted_*` helpers |
| `Generate.pm` | Pure writer for menu and form text from a plain data description (the inverse of `MenuFile` and `FormFile`); refuses a value that could start a new line or block. | `ccfe-gen` |
| `Generate/CtrlExec.pm` | Pure mapping of `ctrl-exec-cli discovery --json` output to a menu and one form per script (flags, enums, repeat arrays, defaults, confirm). | `ccfe-gen ctrl-exec` |
| `Messages.pm` | Pure parser for message files (`ID = "text"` data lines; nothing is evaluated). | `load_msgs` |
| `Theme.pm`    | Optional colour: pre-creates `COLOR_PAIR(n)` over the default background so `*_attr` config can reference colour. The one effectful piece (`init_pair`) runs after `start_color()`. | colour set-up at startup |

Each module carries full POD — `perldoc CCFE::FormFile` (etc.) for the
function-level reference. The boundary in every case is the same: **the module
parses or computes; `ccfe.pl` keeps the file I/O, the curses calls and the
dispatch.**

## What is *not* here

Per-screen run state (the live `%form`/`%menu`, the field-pointer arrays, the
field-value map) is **not** on `Context` and **not** in a module — it stays in
per-call lexicals inside `ccfe.pl`'s `do_form`/`do_menu`, so nested-screen
recursion keeps the old `local`-scoped semantics. See `docs/history/M7-CTX-PLAN.md`.

## Conventions for new modules

- `use v5.36;` and an `our $VERSION`.
- Pure where possible: take what you need as arguments, return data; let
  `ccfe.pl` keep the side effects. If you must touch curses, isolate it in one
  clearly-named effectful function (as `Theme::init_standard_pairs` does).
- Add POD (`=head1 NAME/SYNOPSIS/DESCRIPTION/FUNCTIONS/SEE ALSO`).
- Add a `t/NN-<name>.t` that drives the pure functions directly.
- The CI gate covers `src/lib` (but **not** `ccfe.pl`): `perl -c`,
  `prove -lr t/`, `perlcritic --profile .perlcriticrc src/lib`, and perltidy on
  `src/lib`. Keep all four green.
