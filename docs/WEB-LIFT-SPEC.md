# A second front end by lifting the logic: specification kept in reserve

Written 1 December 2026. `ccfe-web` was built the other way (it mirrors the
real `ccfe`; see `ccfe-web(1)` and `CCFE::Mirror`). This document records the
alternative that was considered, so it can be picked up if the mirror design
is ever reconsidered.

## The idea

Move everything that decides what happens out of `src/ccfe.pl` into modules
with no terminal in them. The curses program and a web program are then two
faces over one engine, and the web face needs no `ccfe` process and no
pseudo-terminal for menus, forms and `run:`.

## What it would cost

The parsers and rules are already pure modules (`MenuFile`, `FormFile`,
`Action`, `Subst`, `Restrict`, `Filter`, `ListJSON`, `Capture`, `SaveFile`).
The glue between them lives in `ccfe.pl` and reads its file-scoped globals and
`$ctx`; it cannot be loaded without curses. These would have to move:

| Ref | What moves | Where it is today |
|---|---|---|
| L1 | Install and search paths, object finding | `set_install_dirs`, `set_search_paths`, `load_menu`, `load_form`, `get_shortcut` |
| L2 | Configuration, with curses attributes kept as names until a face resolves them | `load_config`, `set_cfg_defaults`, `reload_config`, `expand_vars` |
| L3 | Field defaults and form init | `resolve_field_defaults`, `run_form_init`, `build_form_fields` (the part that is not layout) |
| L4 | Starting children: the spawn plan, restricted wrappers, PATH building, the capture loop with a per-line callback | `spawn_plan`, `restricted_*`, `ccfe_path`, `capture_output`, `exec_command`, `call_system` |
| L5 | Form logic: pick-list values, substitution on submit, form chaining, persistent fields | `form_value_list`, `form_subst_values`, `subst_command`, `run_form_submit`, the `$prepare_action` and `$save_persistent` closures |
| L6 | The action dispatch and its options (confirm, log, wait_key) | `run_menu_action`, `apply_action_opts`, `log_action_run` |
| L7 | Messages, logging, notifications, object search | `load_msgs`, `trace` and friends, `check_notify`, `build_object_index` |

Each step changes no behaviour and is held by the existing gate. Together they
touch several thousand lines.

## What would still need a terminal

`system:`, `exec:` and the shell key give the terminal to a program. A web
face needs a pseudo-terminal and a terminal pane for those in either design.

## Why the mirror was chosen

- One program, so the two faces cannot drift apart; the lift relies on tests
  to hold them together.
- About two hundred lines of hooks in `ccfe.pl` against several thousand
  lines moved.
- The curses screen is available in the browser as it stands (the Console
  button), which the lift does not give.

## When the lift would be the better choice

- Many simultaneous web users on one host, where a `ccfe` process and a
  pseudo-terminal for each session costs too much.
- A face that must run where curses is not installed.
- An interface that is not screen-shaped at all, for example a stateless API
  that runs one named action per request.

L1, L2 and L4 are worth doing for their own sake whenever `ccfe.pl` is next
refactored; they are the parts a headless tool (`ccfe -k`, `--dump`) already
half needs.
