# updates — Specification (v2.6.0)

This document is the **source of truth** for how the `updates` CLI behaves: flags, output, exit codes, module contracts, configuration, and release invariants.

If anything here disagrees with other docs, update the other docs (or this spec) so they match.

## 0) Metadata

- **Title:** updates specification
- **Owner (DRI):** Aman Thanvi (@amanthanvi)
- **Status:** Released
- **Last updated:** 2026-12-25
- **Release date:** 2026-12-25
- **Links:** [Repository](https://github.com/amanthanvi/updates)

## 1) Executive Summary

### 1.1 What we're building

A cross-platform CLI that updates common macOS, Linux, WSL, and Windows development tooling with a single command. The Unix implementation remains a single-file Bash entrypoint; native Windows support is delivered through PowerShell 7 entrypoints (`updates.cmd`, `updates.ps1`) plus a versioned payload layout.

### 1.2 Problem statement / why now

Developers maintain a growing set of global tools and runtimes that each have their own update workflow. Running 5-10 separate update commands is tedious, easy to forget, and error-prone, and those workflows now span macOS, Linux distros, WSL, and native Windows. `updates` consolidates this into a single, safe-by-default command with dry-run, scoping, structured output for automation, and a first-party GitHub-only self-update channel.

v2.1 preserves the stable v2 contract. Patch release v2.1.1 filters Node upgrade plans, isolates npm installs per package, and adds conservative shared Git synchronization. Patch release v2.1.2 adds authoritative active-runtime engine preflights for every planned npm candidate. Patch release v2.1.3 prefers fnm-managed Node tools and updates pi with its installed extensions.

v2.2 adds the default-on `skills` module for project and global scopes, including the caller's project directory on native Windows. Unix commands now support cancellation, live phases and elapsed progress, streamed diagnostics, and scoped non-interactive Homebrew confirmation. Patch release v2.2.1 retargets the Claude module to `claude install latest` on Bash and native Windows.

v2.3 preserves the stable v2 contract. At `info`/`debug`, Bash and native Windows runs end with a human-only `Results` recap and resurfaced warnings, plus a `--only` retry hint after failures; empty Bun global installs count as up to date. The last `--only` now wins, and empty `--only`, `--skip`, and `--log-file` values are usage errors. Patch release v2.3.1 makes `--log-file` refuse an option as its path, follows the user's own Claude Code channel, limits `skills` to global scope unless configured otherwise, skips an active Python virtual environment, and hardens self-update on Unix and native Windows. Patch release v2.3.2 makes Ctrl+C and SIGTERM stop a tool's own workers on Unix and stops finished runs from holding a pipeline open.

v2.4 preserves the stable v2 contract. `--check` lists available updates without installing them, runs end with the versions they changed, and one run changes things at a time. New modules cover GitHub CLI extensions and the Codex, OpenCode, and Cursor CLIs; `go` finds installed binaries; `repos` takes patterns; and `--require` fails a run whose module was skipped.

### 1.3 Success metrics

- **Primary KPIs:**
  - All 22 modules pass lint + stub/contract tests across macOS, Linux, and Windows.
  - JSONL output is parseable by `jq` for all event types.
  - Config file (`~/.updatesrc`) correctly sets defaults overridden by CLI flags across `HOME`/`USERPROFILE` layouts.
- **Guardrails:**
  - No module mutates state in `--dry-run` mode.
  - Self-update never corrupts the installed entrypoint or payload (GitHub asset digest + `SHA256SUMS` + manifest verified).
  - `--json` mode produces valid JSONL on stdout with zero human-readable text mixed in.
  - Official self-update for `updates` itself only trusts first-party GitHub release artifacts.
- **"Done means":**
  - A user can run `updates` on a fresh macOS, Linux, or Windows machine, have all available modules detected and updated, and pipe `--json` output to a script for CI integration.

### 1.4 Non-goals / out of scope

- Not a general-purpose package manager.
- Not an installer for dependencies (`brew`, `pipx`, `mas`, etc.).
- Not an automatic macOS upgrade tool (the `macos` module lists updates; it does not install them).
- No rich TUI, no interactive prompts (beyond what underlying tools produce).
- No telemetry or phone-home beyond self-update checks.
- No plugin/extension system for user-defined modules (modules are hardcoded).
- No third-party package-manager distribution channel for `updates` itself in `v2.0.0`.

## 2) Users & UX

### 2.1 Personas

- **Solo developer (primary):** Uses a Mac, Linux workstation, WSL distro, or Windows machine with Homebrew, Node, Python, Rust, Bun, etc. Wants a single command to keep everything current. Runs manually or via cron.
- **CI/automation user:** Runs `updates --json -n --no-self-update` in a pipeline to produce structured upgrade reports or keep build images current.
- **Polyglot developer:** Uses mise/asdf for runtime management, uv for Python tooling, Go for CLI tools, and winget/Bun on Windows. Wants all of these covered without remembering individual update commands.

### 2.2 Primary flows

- **Flow 1 — Default run:** `updates` (auto-detects available modules, runs safe defaults, prints human-readable progress and summary).
- **Flow 2 — Scoped run:** `updates --only brew,node --dry-run` (preview what would change for specific modules).
- **Flow 3 — Full upgrade:** `updates --full` (platform-specific "everything": casks/mas/macos on macOS, every supported module on native Windows).
- **Flow 4 — CI/scripted:** `updates --json -n --no-self-update --log-level warn` (structured output, non-interactive, quiet).

### 2.3 UX states checklist

- **Loading:** Module boundary line printed (`==> <module> START`); underlying tool output streams through.
- **Empty:** "All packages are up-to-date" message per module when nothing to upgrade.
- **Error:** `ERROR: ...` on stderr; module marked FAIL in summary; exit code 1. The closing recap shows why each module failed or was skipped, and the run ends with a `--only` retry hint; `--log-level warn` keeps the failures and the hint, and `error` hides both.
- **Permission denied:** `WARN:` message when self-update lacks write access or a valid Windows install receipt; the run skips gracefully instead of elevating on Windows.
- **Offline/degraded:** Self-update skips on network failure, with a warning only when `--self-update` asked for it; individual modules fail based on their own tool's behavior.
- **Accessibility:** Plain-text output; emoji disabled with `--no-emoji`; colors disabled with `--no-color` / `NO_COLOR=1`.

## 3) CLI Contract (v2.0 stability guarantee)

The `v2.0.0` contract freezes: flag names, module names, exit codes, output format (boundary lines + summary), environment variables, JSONL event types, and the canonical self-update source. Adding new flags/modules in minor versions is allowed; removing or renaming is a breaking change requiring a major version bump.

### 3.1 Invocation

`updates [options]`

Native Windows supports `updates.cmd` as the user-facing launcher and `updates.ps1` as the stable bootstrap. macOS, Linux, and WSL continue to use the `updates` Bash entrypoint.

The CLI takes no positional arguments. Unknown options or unexpected arguments **MUST** error with exit code `2`. `--` may end the argument list, but nothing may follow it: any argument after `--` is unexpected, even one that looks like an option. On native Windows, `updates.ps1` has no parameter block, so PowerShell's parameter binder never consumes `--` or claims arguments such as `-o` or `-Verbose`; `pwsh -File` still splits `-name:value` arguments before the payload sees them.

### 3.2 Exit codes

| Code  | Meaning                                                                               |
| ----- | ------------------------------------------------------------------------------------- |
| `0`   | Success (including modules skipped due to missing deps)                               |
| `1`   | One or more selected modules failed                                                   |
| `2`   | Usage / configuration error (unknown flag, invalid value, unsupported platform, etc.) |
| `3`   | `--check` only: updates are available                                                 |
| `130` | Interrupted (`SIGINT` on Unix; `Ctrl+C` / `Ctrl+Break` on Windows)                    |
| `143` | Terminated (`SIGTERM` on Unix; cooperative terminate path on Windows)                 |

### 3.3 Options

Native Windows has no `brew`, `mas`, or `macos` module, so `--brew-mode`, `--[no-]brew-cleanup`, `--[no-]mas-upgrade`, and `--[no-]macos-updates` are unknown options there (exit `2`). The config keys for them have no effect, although an invalid `MAS_UPGRADE` or `MACOS_UPDATES` still causes a warning.

Information:

- `-h`, `--help`: print help and exit `0`.
- `--version`: print the SemVer version (e.g. `2.0.0`) and exit `0`.
- `--list-modules`: print the module list and exit `0`.
- `--doctor`: run local, read-only integrity checks and exit `0` when required checks pass (warnings allowed), `1` when a check fails, or `2` for usage/configuration errors. Doctor never accesses the network or repairs state.

- `--check`: list available updates and exit; see §3.9. Cannot be combined with `--dry-run` or `--doctor` (exit `2`).

Execution control:

- `--dry-run`: **MUST NOT** execute mutating commands; prints what would run.
- `--only <list>`: run only the named modules (CSV or quoted space-separated); the last `--only` wins.
- `--skip <list>`: skip the named modules.
- `--require <list>`: fail a module in this list if it is skipped. Naming a module that the platform does not support or the run does not select **MUST** exit `2`. Repeated `--require` flags accumulate.
- `--strict`: stop on the first module failure.
- `-n`, `--non-interactive`: avoid interactive prompts when possible.

Output:

- `--log-level <level>`: set output verbosity. Levels: `error`, `warn`, `info` (default), `debug`.
  - `error`: only ERROR messages.
  - `warn`: WARN + ERROR messages.
  - `info`: normal progress output (default; equivalent to previous behavior without `--quiet` or `--verbose`).
  - `debug`: all output including commands being run (prefixed with `+`).
- `--json`: emit JSONL events to stdout; human-readable output goes to stderr.
- `--no-emoji`: disable emoji in output.
- `--no-color`: disable ANSI colors.
- `--log-file <path>`: append all output to a log file (colors disabled in file); the path must be non-empty and must not be an option (see §3.7).

Self-update:

- `--self-update` / `--no-self-update`: enable/disable self-update (default enabled).
- Custom self-update repos are not supported in `v2.0.0`; `UPDATES_SELF_UPDATE_REPO` is removed and setting it is an error.

Configuration:

- `--no-config`: ignore `~/.updatesrc` config file.

Brew:

- `--brew-mode <mode>`: Homebrew upgrade scope. Modes:
  - `formula` (default): upgrade formulae only.
  - `casks`: upgrade formulae + casks.
  - `greedy`: upgrade formulae + casks (greedy).
- `--brew-cleanup` / `--no-brew-cleanup`: run `brew cleanup` after upgrade (default disabled, also with `--full`). Homebrew itself cleans up each formula it upgrades and everything every 30 days, unless `HOMEBREW_NO_INSTALL_CLEANUP` is set.

Module presets:

- `--full`: enable the "everything" preset:
  - sets `--brew-mode greedy`
  - enables `--mas-upgrade` and `--macos-updates`
  - runs all other auto-detected modules (including `uv`, `mise`, and `go`)
  - on native Windows, selects every supported Windows module and ignores `SKIP_MODULES` from config; explicit `--skip` still wins
- `--mas-upgrade` / `--no-mas-upgrade`: enable the `mas` module (default disabled).
- `--macos-updates` / `--no-macos-updates`: enable the `macos` module (default disabled).
- `--mas-upgrade`, `--macos-updates`, and `--full` run the modules they enable even if `SKIP_MODULES` in config lists them, because flags win over config (§4.1). On macOS and Linux, `--full` still leaves out other modules in `SKIP_MODULES`. `--skip` always wins.

Python:

- `--pip-force`: bypass the guarded user-site fallback in PEP 668 environments and pass `--break-system-packages` to `pip` system-scope installs (unsafe).
- `--parallel <N>`: parallelism for non-guarded Bash pip upgrades (default `4`, from `1` to `999`). Native Windows rejects the CLI flag and warns+ignores `PARALLEL` in config.

**Deprecated flags (accepted with WARN in 0.9.0; removed in 1.0.0):**

| Old flag                         | Replacement           | Notes                                          |
| -------------------------------- | --------------------- | ---------------------------------------------- |
| `--brew-casks`                   | `--brew-mode greedy`  | Matches v0.x default (`--brew-greedy` enabled) |
| `--no-brew-casks`                | `--brew-mode formula` |                                                |
| `--brew-greedy`                  | `--brew-mode greedy`  | Only meaningful when casks are enabled         |
| `--no-brew-greedy`               | `--brew-mode casks`   | Keeps casks but disables greedy                |
| `-q`, `--quiet`                  | `--log-level warn`    |
| `-v`, `--verbose`                | `--log-level debug`   |
| `--python-break-system-packages` | `--pip-force`         |

If you previously used `--brew-casks --no-brew-greedy`, the equivalent is `--brew-mode casks`.

### 3.4 --brew-mode details

`--brew-mode` replaces the previous `--brew-casks` and `--brew-greedy` boolean flags with a single enum:

| Mode      | `brew update` | `brew upgrade` args                     | Notes                                          |
| --------- | :-----------: | --------------------------------------- | ---------------------------------------------- |
| `formula` |      Yes      | `--formula`                             | Default. Safe; no app bundle changes.          |
| `casks`   |      Yes      | _(no flag — upgrades formulae + casks)_ | Includes cask upgrades.                        |
| `greedy`  |      Yes      | `--greedy`                              | Includes greedy cask upgrades.                 |

`--full` sets `--brew-mode greedy` (among other things).

### 3.5 --log-level details

Replaces the previous `--quiet` / `--verbose` boolean flags with a single enum:

| Level   | Behavior                                                                    |
| ------- | --------------------------------------------------------------------------- |
| `error` | Only `ERROR:` messages on stderr. Module boundaries and summary suppressed. |
| `warn`  | `WARN:` + `ERROR:` messages. Module boundaries and summary still print, and failed modules are listed at the end. |
| `info`  | Normal progress output (default).                                           |
| `debug` | All output, including commands prefixed with `+`.                           |

When `--json` is active, `--log-level` controls the verbosity of human output on stderr. JSONL on stdout always includes all event types regardless of log level.

### 3.6 --pip-force details

Replaces `--python-break-system-packages`. In PEP 668 externally-managed environments, this bypasses the guarded user-site fallback and passes `--break-system-packages` to system-scope `pip install` calls. This is dangerous and should only be used when the user explicitly wants to override system Python protections. On Unix, the option is left out when pip does not have it (before 23.0.1).

### 3.7 Module lists (--only, --skip)

Module lists are parsed from a **single argument**:

- CSV is recommended: `--only brew,node`
- Whitespace inside the argument is supported, but must be quoted: `--only "brew node"`

If `--only`/`--skip` includes an unknown module, the CLI **MUST** exit with code `2`. Names are lowercase; native Windows also accepts them in any case.
If `--only` includes a module that is not supported on the current platform, the CLI **MUST** exit with code `2`.

Repeated `--only` flags do not accumulate: the last one wins and replaces any earlier list, so appending the retry hint's `--only <csv>` reruns just those modules. An `--only` or `--skip` value that names no modules (for example `--only ""` or `--skip " , "`) **MUST** exit with code `2`, as must an empty `--log-file` path, or one that starts with `--` or is `-n` or `-h`: that is a forgotten path, not a file name (`./--name` still works). Repeated `--skip` flags accumulate.

Precedence: `--skip` overrides `--only`.

### 3.8 --json (JSONL streaming output)

When `--json` is passed:

- **stdout** emits one JSON object per line (JSONL). No human-readable text is mixed in.
- **stderr** receives human-readable output (controlled by `--log-level`).
- Each JSON line has an `"event"` field. Event types:

| Event          | Fields                                                                     | Emitted when                                   |
| -------------- | -------------------------------------------------------------------------- | ---------------------------------------------- |
| `module_start` | `event`, `module`, `timestamp`                                             | A module begins execution                      |
| `module_end`   | `event`, `module`, `status` (`ok`\|`skip`\|`fail`), `seconds`, `timestamp` | A module finishes                              |
| `upgrade`      | `event`, `module`, `package`, `from`, `to`, `timestamp`                    | A package's version changed (`from` is empty for a new package) |
| `log`          | `event`, `module`, `message`, `timestamp`                                  | A normal log line is emitted                   |
| `warn`         | `event`, `module`, `message`, `timestamp`                                  | A warning is emitted                           |
| `error`        | `event`, `module`, `message`, `timestamp`                                  | An error is emitted                            |
| `summary`      | `event`, `ok`, `skip`, `fail`, `total_seconds`, `failures`, `timestamp`    | Run completes                                  |
| `doctor_check` | `event`, `check`, `status` (`ok`\|`warn`\|`fail`), `message`, `timestamp` | A doctor check completes                       |
| `outdated`     | `event`, `module`, `package`, `from`, `to`, `timestamp`                    | `--check` found an update (`from` is empty when unknown) |
| `check_result` | `event`, `module`, `status` (`outdated`\|`current`\|`unknown`\|`skip`\|`fail`), `count`, `message`, `timestamp` | `--check` finished a module |
| `check_summary` | `event`, `packages`, `outdated`, `current`, `unknown`, `skip`, `fail`, `timestamp` | `--check` completes; `packages` counts updates, the rest count modules |
| `doctor_summary` | `event`, `ok`, `warn`, `fail`, `timestamp`                              | Doctor completes                               |

Control characters in strings are escaped, so every line is valid JSON. `timestamp` is ISO 8601 UTC (e.g. `2026-02-07T12:00:00Z`).

`upgrade` events come after the module's work and before its `module_end`, from comparing installed versions before and after (§7.5). Modules without an inventory emit none.

### 3.9 --check

Lists what a run with the same options would update. It installs nothing, never uses `sudo`, never asks a question, and never self-updates. It may refresh a tool's own index: `brew outdated` updates Homebrew's on Homebrew's schedule, and repos are fetched, not merged. Without a usable `ncu`, `node` runs npm-check-updates through `npx`, which downloads it to npm's cache, as a run does.

- Each selected module ends in one state: outdated, up to date, can't tell, skipped, or failed. "Can't tell" means the tool has no read-only query for all or part of what a run would update, such as a standalone Bun itself; it is never reported as up to date.
- A check that failed partway still lists what it found, and counts it in `packages`.
- Exit code: `1` if any query failed, otherwise `3` if anything is outdated, otherwise `0`. "Can't tell" does not affect it.
- Human output is one line per module, up to 20 packages each (all at `debug`), and a closing `==> CHECK packages=<N> outdated=<N> current=<N> unknown=<N> skip=<N> fail=<N>`. `--json` emits the `outdated`, `check_result`, and `check_summary` events instead of module events.
- System package managers answer from their last index refresh, because refreshing needs root; the module's remark names the command that refreshes it. When zypper skipped repositories (exit code `106`), the remark says so, and an empty list is "can't tell".
- A repo that a run would skip is not fetched, and one whose history has diverged is a failure, as in a run. Fetches use SSH in batch mode unless a custom SSH command is configured.
- Candidates are what the tool reports. Guards that run at upgrade time, such as the npm engine check, can still skip one.

## 4) Configuration File (~/.updatesrc)

### 4.1 Format & precedence

`~/.updatesrc` is an optional, line-oriented `KEY=value` file. Lines starting with `#` are comments. Empty lines are ignored. The parser tolerates a UTF-8 BOM and does not shell-source the file.

Home resolution is `HOME` first; on Windows, `USERPROFILE` is the fallback when `HOME` is unset.

**Precedence:** config file < CLI flags. CLI flags always win. Environment variables (`UPDATES_*`) are separate and follow existing behavior.

The file is skipped if it does not exist. Pass `--no-config` to ignore it entirely.

### 4.2 Supported keys

| Key             | Type                   | Maps to                     | Example                                                                    |
| --------------- | ---------------------- | --------------------------- | -------------------------------------------------------------------------- |
| `SKIP_MODULES`  | CSV                    | `--skip`                    | `SKIP_MODULES=python,mas`                                                  |
| `BREW_MODE`     | enum                   | `--brew-mode`               | `BREW_MODE=greedy`                                                         |
| `BREW_CLEANUP`  | 0/1                    | `--[no-]brew-cleanup`       | `BREW_CLEANUP=1`                                                           |
| `MAS_UPGRADE`   | 0/1                    | `--[no-]mas-upgrade`        | `MAS_UPGRADE=1`                                                            |
| `MACOS_UPDATES` | 0/1                    | `--[no-]macos-updates`      | `MACOS_UPDATES=1`                                                          |
| `LOG_LEVEL`     | enum                   | `--log-level`               | `LOG_LEVEL=warn`                                                           |
| `PARALLEL`      | int                    | `--parallel`                | `PARALLEL=8`                                                               |
| `PIP_FORCE`     | 0/1                    | `--pip-force`               | `PIP_FORCE=1`                                                              |
| `SELF_UPDATE`   | 0/1                    | `--[no-]self-update`        | `SELF_UPDATE=0`                                                            |
| `NO_EMOJI`      | 0/1                    | `--no-emoji`                | `NO_EMOJI=1`                                                               |
| `NO_COLOR`      | 0/1                    | `--no-color`                | `NO_COLOR=1`                                                               |
| `GO_BINARIES`   | CSV (module[@version]) | go binary list, instead of detection | `GO_BINARIES="golang.org/x/tools/gopls,github.com/go-delve/delve/cmd/dlv"` |
| `REPOS_DIR`     | path                   | repos module base directory | `REPOS_DIR=/home/user/projects`                                            |
| `NODE_NPM_INSTALL_FLAGS` | string (whitespace-separated flags) | extra flags for `npm install -g` | `NODE_NPM_INSTALL_FLAGS="--legacy-peer-deps"` |
| `REPOS_PATTERNS` | CSV of globs | repos to pull under `REPOS_DIR` (default `aman-*-setup`) | `REPOS_PATTERNS=dotfiles,work/*` |
| `REPOS_RUN_SCRIPTS` | 0/1 | run `scripts/update.sh` after a pull (default `1`, or `0` with `REPOS_PATTERNS`) | `REPOS_RUN_SCRIPTS=1` |
| `REQUIRE_MODULES` | CSV | `--require`, for runs that select the module | `REQUIRE_MODULES=brew,node` |
| `CLAUDE_CHANNEL` | `latest` or `stable` | release channel for the `claude` module (default: the channel set in Claude Code) | `CLAUDE_CHANNEL=latest` |
| `SKILLS_PROJECT` | 0/1 | also update skills in the current project | `SKILLS_PROJECT=1` |
| `SKILLS_NPX` | 0/1 | run the skills CLI through `npx` when it is not installed | `SKILLS_NPX=1` |

Unknown keys are silently ignored (forward compatibility).

Native Windows note: `PARALLEL` is only honored by the Bash implementation. The PowerShell runtime warns and ignores `PARALLEL`, and explicit `--parallel <N>` CLI usage exits `2`.

### 4.3 --no-config flag

When passed, `~/.updatesrc` is not read. Useful for CI, testing, and debugging.

## 5) Output & Logging

### 5.1 Human output (boundary lines, summary)

Output is intended to be stable and easy to grep.

- Normal progress goes to **stdout** (or **stderr** when `--json` is active).
- On Unix, managed commands and potentially blocking npm, pip, and Git captures announce their module/package and phase before waiting. While waiting, human progress messages include elapsed time every 30 seconds at `info`/`debug` log levels. They add no JSONL event types or fields. If `updates` itself is killed (such as with `kill -9`), its helper processes notice and end: the one that copies a tool's output within about a second, the one that prints these messages when the next one is due. The latter also ends then if its command is gone.
  - Before each message, the terminal on stdin (or, if stdin is not a terminal, the controlling terminal) is checked with `stty -a`. While it has echo or line editing turned off (`-echo` or `-icanon`) and `updates` is the terminal's foreground job, messages are skipped: a command is reading keys, such as a `[y/n]` confirmation or a password, and a message would push its prompt away. A background run (`updates >log &`) keeps printing, because the mode it sees is set by the shell's prompt; it counts as background only when `ps -o tpgid= -o pgid=` shows another process group in the terminal's foreground. Messages also stay off for as long as a command keeps the terminal in that mode, for example while sudo 1.9.14 and later relays a command through its own pseudo-terminal (its default), or after a command exits and leaves the terminal that way.
  - With a terminal, the message at five minutes and every five minutes after that (every tenth interval; if that interval's message is skipped, the next printed one) adds `if it seems stuck, it may be waiting for input; ` before `Ctrl+C to cancel`, because a command can wait on a prompt that it hides by capturing its own output. Without a terminal, messages never add it.
- A module that fails always prints an `ERROR:` line, and emits a JSONL `error` event, that names it and says what failed.
- Warnings and errors go to **stderr** and are prefixed:
  - `WARN: ...`
  - `ERROR: ...`
- `--log-level warn` suppresses normal output but **MUST NOT** suppress `WARN:`/`ERROR:` messages. `--log-level error` also hides `WARN:` messages, except those about `~/.updatesrc`, which is read before the flags.
- Emoji is enabled by default; `--no-emoji` removes emoji.
- ANSI colors are enabled automatically when output is a TTY; set `NO_COLOR=1` or pass `--no-color` to disable. When `--log-file` is used, colors are disabled in the log file. Human progress and boundary lines are colored only when their own stream (stdout, or stderr under `--json`) is a TTY. On Unix, state-changing command lines are bold and internal check lines are dim.

Standardized boundaries:

- Each selected module prints boundary lines:
  - `==> <module> START`
  - `==> <module> END (<OK|SKIP|FAIL>) (<Ns>)`
- After the run completes, a summary line is printed:
  - `==> SUMMARY ok=<N> skip=<N> fail=<N> total=<Ns> [failures=<csv>]`

A run opens with `Starting updates...` and ends with `Done in <N>s.` A `--dry-run` opens with `Dry run: showing what would run. Nothing will be changed.` and ends with `Dry run finished. Nothing was changed. To apply it, run the same command without --dry-run.` These lines are for people, appear at `info`/`debug`, and may change. When a module failed, `ERROR: Completed ...` and the retry hint (below) come last instead.

Closing recap (additive; the boundary and summary lines above are unchanged):

- At `info`/`debug`, a `Results` block (`Results (dry run)` under `--dry-run`) is printed immediately before the `SUMMARY` line: one line per module, in execution order, with a status marker (`✓`/`✗`/`–`, or `ok`/`FAIL`/`skip` with `--no-emoji`), the module name, its duration (omitted for skips), and an optional note. Notes are `would run` under `--dry-run`, the skip reason, the module's last error, how many versions changed (`<N> changed`, or `no changes` when the version lists match), and/or a warning count. An error quotes the tool's own reason when `updates` kept its stderr: always on native Windows except for `winget`, and on Unix for npm, Bun, pip, `git pull`, `go install`, `uv self update`, and the standalone CLI updaters. The reason is the first line marked as an error, or else the last one, without terminal controls and at most 200 bytes. `macos` says that it only lists updates. On Unix, paths under `$HOME` are shown as `~/...`. Native Windows uses the ASCII markers unless the console encoding is UTF-8.
- Modules skipped because their own tool is missing share one line after the others: `not installed: <list>`. When `--strict` or, on Unix, an interruption ends the run early, `not run: <list>` names the selected modules that never started.
- After an interruption on Unix, the recap marks the module that was running as `interrupted; it may be incomplete` and precedes the `ERROR: Interrupted` line. There is no `SUMMARY` line and no JSONL `summary` event, because the run did not complete.
- At `--log-level warn`, a run with failures prints the `Results` block with only the failed modules and `not run`, and the retry hint. `error` prints neither.
- If versions changed, a `Changed (<N>)` block lists them as `<module>: <package> <from> -> <to>`, with `(new)` for a package that was not there before and at most 20 per module below `debug`.
- If any warnings were emitted, a `Warnings (<N>)` block repeats them as `<module>: <message>` (`updates:` for warnings outside a module). When a skipped module has no explicit skip reason and emitted exactly one warning, that warning is shown on the module's recap line instead.
- When modules failed, the final line after `ERROR: Completed ...` is `Retry just the failures: re-run the same command with --only <csv>`. A required module that was skipped is left out of it, because its reason needs fixing first; the line is omitted when no other module failed. Under `--strict`, it is preceded by `Stopped at the first failure (--strict).` Both are human-only and hidden at `--log-level error`.
- When a run without `--only` skipped every selected module, it warns `no module ran: all <N> selected modules were skipped; if this is a scheduled run, check its PATH` before the recap. The exit code stays `0`.
- The recap goes to the human stream (stderr under `--json`) and never to JSONL.

### 5.2 JSONL event stream contract

See [Section 3.8](#38---json-jsonl-streaming-output) for the full event type table.

- Every JSONL line is a valid JSON object terminated by `\n`.
- The `event` field is always present and is one of the defined event types.
- Unknown event types **MAY** be added in minor versions; consumers **SHOULD** ignore unknown types.

### 5.3 --log-file behavior

`--log-file <path>` duplicates output to the given file by teeing **both stdout and stderr** and appending (`tee -a`). The log directory is created if missing (`mkdir -p`). Colors are stripped from the log file.

When `--json` is active, the log file receives the human-readable stderr output, not the JSONL stream.

### 5.4 Unix command execution and cancellation

- Shared Bash 3.2-compatible execution and capture helpers preserve command exit statuses and foreground interactive stdin. Commands do not inherit the script's private file descriptors, so a process a tool leaves running does not hold a caller's pipeline open.
- An inherited `CDPATH` is ignored.
- Commands start with SIGINT at its default, so Ctrl+C in a terminal reaches a tool and its workers as it does without `updates`. Bash before 4.3 cannot do this for a background command, so on macOS `/bin/zsh` starts it. A run that was itself started with SIGINT ignored passes that on instead.
- SIGINT/SIGTERM interrupt waits, stop owned children, their descendants (found by parent PID), and output helpers, clean temporary resources, and exit `130`/`143`, respectively. After Ctrl+C in a foreground terminal, a tool has up to 5 seconds to exit by itself. Then, or at once for any other signal, it gets SIGTERM, and SIGKILL 2 seconds later. A command running as another user, such as one started by `sudo`, cannot be signaled and is waited for. A worker that ignores Ctrl+C and whose parent tool has already exited has no parent PID to find it by, so it keeps running, as it would without `updates`. No later module runs after cancellation; cleanup never uses broad process-name kills.
- On native Windows, Ctrl+C reaches a tool through the console and ends `updates` at once, with one exception. A batch file such as `npm.cmd` would leave its `cmd.exe` waiting at a hidden `Terminate batch job (Y/N)?` question, so it gets 2 seconds to exit and is then ended together with what it started. It is also ended when `updates` itself is killed, as PowerShell does on Ctrl+C when it captures or redirects the output.
- `updates.ps1` started inside a PowerShell session runs in a process of its own, so Ctrl+C ends the run and not the session.
- Long installations continue until completion or cancellation; no automatic installation timeout is added. Cancellation does not roll back changes already made by an underlying tool.

### 5.5 Color / emoji

- ANSI colors are enabled when stderr/stdout are TTYs and `NO_COLOR` is not set.
- `--no-color` or `NO_COLOR=1` disables colors globally.
- `--no-emoji` disables emoji in output.
- `TERM=dumb` disables colors.

## 6) Environment Variables

| Variable                     | Default | Description                                                      |
| ---------------------------- | ------- | ---------------------------------------------------------------- |
| `UPDATES_ALLOW_NON_DARWIN=1` | unset   | Allow running on unsupported OSes (prints warning)               |
| `UPDATES_SELF_UPDATE=0`      | `1`     | Disable self-update                                              |
| `UPDATES_SELF_UPDATED=1`     | unset   | Internal guard: skip a second self-update after successful re-exec/relaunch |
| `UPDATES_RUN_LOCK_PID`       | unset   | Internal: PID of the run that holds the lock, so scripts it starts can run `updates` |
| `UPDATES_PROGRESS_INTERVAL`  | `30`    | Internal (tests): seconds between Unix `still running` messages; anything but a whole number from `1` to `9999` means `30` |
| `NO_COLOR=1`                 | unset   | Disable ANSI colors                                              |
| `CI`                         | unset   | When set, self-update is disabled                                |

If `UPDATES_SELF_UPDATE_REPO` is set, the CLI **MUST** print an error and exit `2`. Custom self-update repos were removed in `v2.0.0`.

## 7) Module System

### 7.1 Principles

- Each module has a canonical public name; the Unix implementation uses Bash functions named `module_<name>()`, while the native Windows implementation uses PowerShell functions with the same public module names.
- Modules are run sequentially in a fixed order.
- Some modules are **opt-in** in default runs for safety (`mas`, `macos`).
- `--brew-mode` defaults to `formula` (safe).
- Modules are command-driven and auto-detected.
- Unsupported modules auto-skip in default runs; `--only <module>` against an unsupported module **MUST** exit `2`.

### 7.2 Module list & platform matrix

Execution order: `brew`, `shell`, `repos`, `linux`, `winget`, `node`, `bun`, `python`, `uv`, `mas`, `pipx`, `rustup`, `gh`, `claude`, `codex`, `opencode`, `cursor`, `pi`, `skills`, `mise`, `go`, `macos`.

| Module   | macOS | Linux | WSL | Windows | Notes |
| -------- | :---: | :---: | :-: | :-----: | ----- |
| `brew`   |  Yes  |  Yes  | Yes |   No    | Requires `brew` |
| `shell`  |  Yes  |  Yes  | Yes |   No    | Requires `git`; updates Oh My Zsh + custom plugins/themes |
| `repos`  |  Yes  |  Yes  | Yes |   No    | Requires `git`; updates repos that match `REPOS_PATTERNS` under `REPOS_DIR` or `~/GitRepos` |
| `linux`  |  No   |  Yes  | Yes |   No    | Requires a supported package manager + optional `sudo` |
| `winget` |  No   |  No   | No  |   Yes   | Requires `winget`; default-on on native Windows |
| `node`   |  Yes  |  Yes  | Yes |   Yes   | Requires `npm`; resolves npm-check-updates per platform |
| `bun`    |  Yes  |  Yes  | Yes |   Yes   | Requires `bun`; global package upgrades always, Bun CLI upgrade only when standalone-installed |
| `python` |  Yes  |  Yes  | Yes |   Yes   | Requires a resolved Python launcher with `pip` |
| `uv`     |  Yes  |  Yes  | Yes |   Yes   | Requires `uv`; Windows self-update of `uv` only when standalone-installed |
| `mas`    |  Yes  |  No   | No  |   No    | Requires `mas` (opt-in) |
| `pipx`   |  Yes  |  Yes  | Yes |   Yes   | Requires `pipx` |
| `rustup` |  Yes  |  Yes  | Yes |   Yes   | Requires `rustup` |
| `gh`     |  Yes  |  Yes  | Yes |   Yes   | Requires `gh`; upgrades installed extensions |
| `claude` |  Yes  |  Yes  | Yes |   Yes   | Requires `claude`; runs `claude update` |
| `codex`  |  Yes  |  Yes  | Yes |   Yes   | Requires `codex`; skipped when a package manager owns it |
| `opencode` | Yes |  Yes  | Yes |   Yes   | Requires `opencode`; skipped when a package manager owns it |
| `cursor` |  Yes  |  Yes  | Yes |   Yes   | Requires `cursor-agent`; skipped when a package manager owns it |
| `pi`     |  Yes  |  Yes  | Yes |   Yes   | Requires `pi`; runs `pi update --all` |
| `skills` |  Yes  |  Yes  | Yes |   Yes   | Requires `skills` (or `npx` with `SKILLS_NPX=1`); updates global skills |
| `mise`   |  Yes  |  Yes  | Yes |   No    | Requires `mise` |
| `go`     |  Yes  |  Yes  | Yes |   Yes   | Requires `go`; detected or listed binaries |
| `macos`  |  Yes  |  No   | No  |   No    | Requires `softwareupdate` (opt-in) |

Native Windows default runs auto-select `winget`, `node`, `bun`, `python`, `uv`, `pipx`, `rustup`, `gh`, `claude`, `codex`, `opencode`, `cursor`, `pi`, `skills`, and `go` when their backing commands or config are present. `mise` remains deferred on native Windows until installer ownership can be handled safely.

### 7.3 Module execution order

Fixed: `brew` > `shell` > `repos` > `linux` > `winget` > `node` > `bun` > `python` > `uv` > `mas` > `pipx` > `rustup` > `gh` > `claude` > `codex` > `opencode` > `cursor` > `pi` > `skills` > `mise` > `go` > `macos`.

Rationale: platform package managers first (`brew`, `linux`, `winget`), then git-backed local repos, then language/runtime tools, then opt-in system modules last.

### 7.4 Skip vs failure semantics

Internally:

- Return `0`: success.
- Return `1`: failure.
- Return `2`: skipped (missing dependency in auto-detect mode).

User-visible:

- Skipped modules do not make the overall run fail.
- Failed modules make the run exit `1`.
- With `--strict`, the script stops at the first failure.

### 7.5 Installed versions

Before and after a module runs, `updates` lists its installed versions with local, read-only commands and records every package whose version differs, including after a partial failure. The lists are skipped for `--dry-run`, and when nobody would see the result (`--log-level` below `info` without `--json`). `skills`, `winget`, and `macos` have no inventory. When a package is installed in several versions, the change names the versions that appeared and those that went away. A failed listing never affects the module's result.

### 7.6 One run at a time

A run that can change things holds a per-user lock from before self-update until it exits. A second run **MUST** print an error and exit `1` without running modules. `--check`, `--dry-run`, and `--doctor` neither take nor wait for the lock, and a script started by the run that holds it may run `updates`.

- Unix: the file `run.lock` in the cache directory (§9), with the owner's PID and start time. A lock whose owner no longer runs is replaced; when several runs find one, only one of them replaces it.
- Native Windows: the file `run.lock` in the cache directory, held open without sharing. A run closes it at the end, and Windows does if the process is killed.
- Without a usable cache directory, runs continue without a lock.

## 8) Module Specifications

Each module's contract includes: required commands, what it runs, and side effects.

### 8.1 `brew`

Purpose: update and upgrade Homebrew formulae (and optionally casks).

- Requires: `brew`
- Non-dry-run commands:
  - `brew update`
  - `--brew-mode formula`: `brew upgrade --formula`
  - `--brew-mode casks`: `brew upgrade`
  - `--brew-mode greedy`: `brew upgrade --greedy`
  - If `--brew-cleanup`: `brew cleanup`
- On Unix, `-n` / `--non-interactive` sets `HOMEBREW_NO_ASK=1` only for brew commands to disable Homebrew upgrade-table confirmation. Interactive runs retain Homebrew prompts and print an info-level hint before upgrading. No persistent environment or Homebrew configuration changes are made.
- Side effects: upgrades Homebrew-managed packages.

### 8.2 `shell`

Purpose: update common shell customization tooling (Oh My Zsh) and its git-backed custom plugins/themes.

- Requires: `git`
- Detection:
  - Oh My Zsh directory: `$ZSH` (if set and exists) or `~/.oh-my-zsh`
  - Custom directory: `$ZSH_CUSTOM` (if set) or `<ZSH>/custom`
  - Plugin/theme repos detected in `<custom>/plugins/*` and `<custom>/themes/*` (directories with `.git`).
- Git preflight runs one `git status --porcelain=v2 --branch --untracked-files=no` per repo and skips with a warning when it is on a detached HEAD, has no upstream (or the upstream branch is gone), or has uncommitted tracked changes.
- A clean repo whose local and upstream histories have diverged fails the module without merging, rebasing, resetting, or changing branches.
- Non-dry-run: `git -C <dir> pull --ff-only` for each detected repo.
- With `-n`: applies `GIT_TERMINAL_PROMPT=0` to Git commands without changing the caller's environment.
- Result aggregation: any hard failure means `FAIL`; at least one successful eligible repo means `OK`; all detected repos skipped by preflight means `SKIP`.
- Side effects: updates repos in-place.

### 8.3 `repos`

Purpose: update development git repos under a base directory.

- Requires: `git`
- Detection:
  - Base directory from `REPOS_DIR` config key, or defaults to `~/GitRepos`.
  - Expands each `REPOS_PATTERNS` glob (default `aman-*-setup`) under it and keeps directories containing `.git`.
  - Skips non-existent or non-git directories silently.
- Uses the same Git preflight and result aggregation as `shell`: detached HEAD, missing upstream, and dirty worktrees warn and skip; diverged histories fail without mutating history.
- Non-dry-run: `git -C <dir> pull --ff-only` for each detected repo.
  - If `./scripts/update.sh` exists and is executable in the repo, runs it after a successful pull. With `REPOS_PATTERNS` set, this needs `REPOS_RUN_SCRIPTS=1`; without it, `REPOS_RUN_SCRIPTS=0` turns it off.
  - Post-pull script failure is a hard repo failure, but remaining repos are still processed.
  - The post-pull script's stdout and stderr stream live to stderr; on failure, the error and closing recap name its exit status and last non-blank output line (terminal escape sequences and control characters stripped, at most 200 bytes, never splitting a UTF-8 character).
- With `-n`: applies `GIT_TERMINAL_PROMPT=0` to pulls and post-pull actions without changing the caller's environment.
- Side effects: updates repos in-place; may run post-pull scripts.

### 8.4 `linux`

Purpose: upgrade Linux system packages using the host distro package manager.

- Runs only on Linux (including WSL).
- Requires one of: `apt-get`, `dnf`, `yum`, `pacman`, `zypper`, `apk`. Requires `sudo` if not root.
- Non-dry-run commands (auto-detected):
  - `apt-get`: `apt-get update` + `apt-get upgrade [-y]` (with `DEBIAN_FRONTEND=noninteractive` when `-n`)
  - `dnf`: `dnf upgrade [-y]`
  - `yum`: `yum update [-y]`
  - `pacman`: `pacman -Syu [--noconfirm]`
  - `zypper`: `zypper [--non-interactive] refresh` + `zypper [--non-interactive] update`. Exit codes `102` (restart the computer), `103` (run again), and `106` (repositories skipped) succeed with a warning.
  - `apk`: `apk update` + `apk upgrade`
- Side effects: upgrades OS-managed packages.

### 8.5 `winget`

Purpose: upgrade installed Windows packages and applications via Windows Package Manager.

- Runs only on native Windows.
- Requires: `winget`
- Non-dry-run: `winget upgrade --all --silent --accept-source-agreements --accept-package-agreements`
- Exit codes `0x8A150014` and `0x8A15002B` (nothing to upgrade) succeed; `0x8A150109` and `0x8A15010B` (restart to finish) succeed with a warning; any other non-zero code fails and is shown in the error.
- `--check` reads the table that `winget upgrade` prints and compares the rows with the count winget prints, which covers all its tables. If they differ, the module "can't tell". Packages in the separate table for explicit targeting are left out, because `--all` does not upgrade them.
- `--dry-run`: prints the command that would run; no package-manager preview parsing is required.
- Side effects: upgrades winget-managed packages/apps.

### 8.6 `node`

Purpose: upgrade global npm packages using `npm-check-updates`.

- Requires: `npm` plus an npm-check-updates adapter that supports `--enginesNode`. In WSL, an npm that belongs to Windows (`npm root -g` prints a Windows path) does not count: the module skips, or fails under `--only`.
- On macOS/Linux, initializes fnm first when available from `PATH`, `$FNM_DIR`, or `~/.local/share/fnm`, then falls back to sourcing `$NVM_DIR/nvm.sh` or `~/.nvm/nvm.sh` before resolving `npm`, `ncu`, or `npx`.
- Adapter resolution order is `ncu`, `ncu.cmd`, then `npx npm-check-updates` on Bash and `ncu.cmd`, `ncu`, then `npx npm-check-updates` on native Windows.
  - Direct `ncu` adapters must advertise `--enginesNode`; incapable direct adapters are bypassed in favor of the next candidate.
  - If no engine-aware adapter is available, a default run warns and skips `node`; explicit `--only node` fails.
  - The same applies when Volta manages Node, because npm-check-updates refuses to run then. Settings that an uninstalled Volta left behind (`VOLTA_HOME`, or a Volta folder on the Windows `PATH`) are hidden from it.
- Non-dry-run: the resolved updater command runs with `-g --enginesNode --jsonUpgraded --packageManager npm` to plan candidate versions. Without `--packageManager`, an npm-check-updates that Bun or pnpm installed lists that manager's packages. Because npm-check-updates evaluates `--enginesNode` against package-file constraints rather than guaranteeing compatibility with the executing runtime, each returned `<name@version>` receives an authoritative `npm install -g [resolution flags...] --dry-run --ignore-scripts --engine-strict -- <name@version>` preflight before installation.
- A preflight `EBADENGINE` warns and skips that candidate. Other preflight failures are inconclusive and preserve the existing real-install path and diagnostics.
- Resolution-affecting `NODE_NPM_INSTALL_FLAGS` are retained for the preflight, while engine overrides such as `--force` are excluded. The real install still receives all configured flags unchanged.
- Candidates that pass or receive an inconclusive preflight are installed independently with `npm install -g [NODE_NPM_INSTALL_FLAGS...] -- <name@version>`.
- `NODE_NPM_INSTALL_FLAGS` defaults to empty, is split on whitespace, and is inserted before the `--` package separator on Bash and native Windows.
- Per package, if npm fails with `ERESOLVE`, retries once with `--legacy-peer-deps`; configured npm flags are retained, duplicate configured `--legacy-peer-deps` is removed for the retry, and the forced retry flag is appended once.
- Per package, if npm succeeds but reports pending global install scripts, retries once with npm's suggested one-shot `--allow-scripts=...` list while retaining configured npm flags.
- Packages that `npm link` ties to a local folder are left alone and are not listed by `--check`, because installing a release would replace the link.
- `EBADENGINE` and other fatal failures are not retried. Remaining compatible packages are still attempted; any final package failure makes the node module fail.
- On Unix, installation stderr streams live while being retained for engine checks and bounded retries; earlier attempt diagnostics therefore remain visible even after a successful retry. Native Windows suppresses superseded first-attempt diagnostics after a successful retry. Final failures retain raw npm diagnostics plus a concise package-specific error.
- Side effects: upgrades global npm packages.

The Git and Node hardening above is implemented behind private command-outcome seams. The authoritative Node engine preflight adds no runtime dependency. These mechanics do not add or change public v2 flags, configuration keys, exit codes, JSONL event types, or summary fields.

### 8.7 `bun`

Purpose: upgrade Bun global packages and, when safe, the Bun CLI itself.

- Runs on macOS, Linux, and native Windows in `v2.0.0`.
- Requires: `bun`
- Non-dry-run:
  - `bun update -g`; Bun's "No package.json, so nothing to update" failure (no global packages installed) is reported as up to date
  - `bun upgrade` only when Bun appears standalone-installed, in `~/.bun/bin` or `$BUN_INSTALL/bin`; if Bun appears package-managed or ownership is unclear, CLI self-update is skipped
- Side effects: upgrades Bun global packages; may upgrade the Bun CLI when ownership is clearly standalone.

### 8.8 `python`

Purpose: upgrade global Python packages with `pip`.

- Requires: a resolved Python launcher with a working `pip` module. Resolution order is `py -3`, then `python`, then `python3`.
- When the interpreter runs in a virtual environment (`sys.prefix` differs from `sys.base_prefix`), a run without `--only` skips, also under `--dry-run` and `--pip-force`: the environment belongs to a project, not to the machine. When `--only` names `python`, the module warns which environment it uses and upgrades that one, without the user site or the PEP 668 guard.
- Editable installs (`pip install -e`) are never upgraded, because that would replace a checkout with a published release. This uses `pip list --exclude-editable`, which needs pip 10 or later. When something is outdated and there are editable installs, every install and guard plan also gets a constraints file (`-c`) that pins each editable install to its version, so another package's new release cannot replace it, and sets the installed version of every other package as its minimum (except for prereleases and versions that are not in standard form), so pip cannot go back to an older one. pip 20.3 or later then picks the newest release that works with the checkout, or fails that package when none does; an older pip installs the newest release anyway and warns about the conflict.
- PEP 668 detection: if externally-managed, Bash defaults to guarded `--user` scope; native Windows defaults to `--user` scope, with `--break-system-packages` when pip supports it, because pip otherwise refuses even that scope. The constraints file then also pins every package outside the user site to its version, because a newer copy in the user site would hide it from every program that uses this Python. A dependency that is not installed yet goes into the user site.
- `--pip-force`: skips the guarded user-site fallback and passes `--break-system-packages` to system-scope pip installs.
- Non-dry-run:
  - Bash implementation, normal or `--pip-force`: `<launcher> -m pip list --outdated --format=json --exclude-editable [--user]`, then `<launcher> -m pip install -U <pkg>` in parallel batches of `--parallel <N>`; pip itself is upgraded while no other pip runs.
  - Bash implementation, externally-managed default: `<launcher> -m pip list --outdated --format=json --exclude-editable --user`, then per-package `pip install -U --user [--break-system-packages if supported] --only-binary=:all: --dry-run --report <report> <pkg>` guard checks. If pip lacks `--dry-run --report`, this path errors under `--only` and skips otherwise. Packages are skipped if the report would install packages absent from the user site, use source distributions, or violate installed/planned dependency requirements. The safe subset is checked again in one combined dry-run, installed in one wheel-only user-site transaction only if that combined plan is safe, then `pip check` runs. If post-install `pip check` failures were already present before install, the guarded path warns instead of failing on the pre-existing environment issue; a problem that the earlier check did not list is new and fails.
  - Native Windows PowerShell implementation: same discovery/install flow as the normal path, but upgrades run sequentially, continue after one package fails, and `--parallel <N>` is rejected.
- pip prints an empty list and succeeds when it cannot read its package index. On native Windows, an empty list therefore counts as up to date only if the index also answers for `pip` itself (`pip index versions pip`, pip 21.2 or later; 403 and 404 are answers). Otherwise the module, or its check, fails. When one of several indexes cannot be read and another answers, the module warns, and its check says so next to the updates it found, or is "can't tell" without any. With `-n` and in `--check`, pip does not use a login from keyring unless `PIP_KEYRING_PROVIDER` (pip 23.1 or later) is set, so an index that needs one cannot be read.
- With `-n`: disables pip input, including Unix discovery and planning calls. Unix background pip installations always disable input, even without `-n`; foreground interactive commands retain input otherwise.
- On Unix, guarded pip installation output streams live. Parallel workers retain separate package logs, identify active packages, and replay each package log when that worker completes, preserving its exit status.
- pip prints an empty list and succeeds when it cannot read its package index. On Unix, `updates` therefore reads pip's log of that call (`PIP_LOG`, a temporary file): if a page could not be fetched and no release was found, the module, or its check, fails. If another index did have releases, the module warns, and its check says so next to the updates it found, or is "can't tell" without any. An index that answers 403 or 404 only does not have the package.
- Side effects: upgrades Python packages; does not upgrade the Python interpreter itself.

### 8.9 `uv`

Purpose: update the `uv` tool itself and all uv-managed tools.

- Requires: `uv`
- Non-dry-run commands:
  - `uv self update` on macOS/Linux/WSL
  - `uv self update` on Windows only when `uv` appears standalone-installed
  - `uv tool upgrade --all`
- When a package manager installed uv, its refusal to update itself is logged and is not a failure. Any other self-update failure fails the module, but the tools are still upgraded.
- Side effects: updates uv binary and all uv-installed tools.

### 8.10 `mas`

Purpose: upgrade Mac App Store apps.

- Disabled by default (enable with `--mas-upgrade`, `--full`, or `--only mas`).
- Requires: `mas`
- Non-dry-run: `mas upgrade`
- mas 4 and later run `sudo` themselves to install an update. With `-n`, when `sudo -n true` fails and `mas outdated` lists updates, the module fails with an explanation instead of letting that `sudo` ask for a password.
- Side effects: upgrades App Store apps.

### 8.11 `pipx`

Purpose: upgrade pipx-managed apps.

- Requires: `pipx`
- Non-dry-run: `pipx upgrade-all`
- Side effects: upgrades pipx-installed tools.

### 8.12 `rustup`

Purpose: update Rust toolchains.

- Requires: `rustup`
- Non-dry-run: `rustup update`
- Side effects: updates installed Rust toolchains/components.

### 8.13 `claude`

Purpose: update the Claude Code CLI.

- Requires: `claude`
- Non-dry-run: `claude update`, which follows the release channel set in Claude Code and updates package-manager installs through their package manager.
- With `CLAUDE_CHANNEL=latest` or `stable`: `claude install <channel>`, which installs the native build on that channel.
- Side effects: updates Claude Code.

### 8.14 `pi`

Purpose: update the `pi` AI coding CLI and its installed extensions (pinned sources are skipped by `pi` itself).

- Requires: `pi`
- Non-dry-run: `pi update --all`
- Side effects: updates `pi` and installed extensions to their latest versions.

### 8.15 `skills`

Purpose: update globally installed agent skills and, optionally, those of the project in the current directory. This does not scan other projects on the machine.

- Requires: an installed `skills` command. With `SKILLS_NPX=1`, `npx --yes skills` is used when it is missing.
  - Without either, default runs log and skip; explicit `--only skills` fails.
- Non-dry-run: `skills update --global`, or `skills update --project --global` with `SKILLS_PROJECT=1`. On native Windows, a project in a network folder is left out with a warning when `skills` or `npx` is a batch file, because `cmd.exe` cannot start there.
- Working directory: preserve the caller's directory on Bash and native Windows; never substitute the `updates` installation directory.
- With `-n` / `--non-interactive`, and always on native Windows (where a question would stay hidden until the command ends), the skills CLI gets no input. It then asks nothing, keeps skills that were deleted upstream, and fails on an update with critical security findings. `--yes` **MUST NOT** be passed, because it installs those.
- Dry run: prints the resolved command; executes nothing.
- Side effects: refreshes tracked skills from their recorded sources (local/node_modules-sourced skills are skipped by the skills CLI itself).

### 8.16 `mise`

Purpose: update mise itself and upgrade all installed tool versions.

- Requires: `mise`
- Non-dry-run commands:
  - `mise self-update` (with `--yes` under `-n`)
  - `mise upgrade`
- When `mise self-update` fails and `mise doctor` reports `self_update_available: no`, a package manager owns mise; that is logged and is not a failure. Any other self-update failure fails the module, but the tools are still upgraded.
- Side effects: updates mise binary and installed tool versions to latest matching constraints.
- Native Windows remains deferred: the official Windows installation paths are Scoop and winget, while `mise self-update` is unavailable for package-managed installs. `updates` has no reliable ownership signal that would distinguish those installs from a manually downloaded binary without adding manager-specific coupling.

### 8.17 `go`

Purpose: update binaries installed with `go install`.

- Requires: `go`
- Detection, when `GO_BINARIES` is unset: `go version -m` on `$GOBIN`, or `bin` in the first `$GOPATH` entry. It includes binaries that `go install <package>@<version>` built, which carry a module checksum. It leaves out ones built from local source, and ones at a commit or prerelease, because `@latest` could downgrade them.
  - Looks up each module with `go list -m <module>@latest` and runs `go install <package>@latest` only when that is newer, keeping the binary's `-tags`.
  - A module whose newest version cannot be found fails the module; the others are still updated.
- `GO_BINARIES`: CSV of `package` or `package@version`, `@latest` when omitted. Each entry is installed on every run, and detection is off. On macOS and Linux, `--check` names the entries it cannot compare, such as ones that are not installed or pinned to another version, and says "can't tell" unless something else is outdated.
- With nothing to update, or when `go env` fails, default runs skip and `--only go` fails. On macOS and Linux, a failure of `go env` is shown in go's own words.
- Side effects: rebuilds and installs Go binaries to `$GOBIN` or `$GOPATH/bin`.

### 8.18 `macos`

Purpose: list available macOS software updates.

- Disabled by default (enable with `--macos-updates`, `--full`, or `--only macos`).
- Requires: `softwareupdate`
- Non-dry-run: `softwareupdate -l`
- Side effects: lists updates only (does not install).

### 8.19 `gh`

Purpose: upgrade GitHub CLI extensions; `gh` itself belongs to its package manager.

- Requires: `gh`. Default runs skip when `gh extension list` fails, for example because `gh` is not signed in, or lists nothing.
- Non-dry-run: `gh extension upgrade --all`

### 8.20 `codex`, `opencode`, `cursor`

Purpose: update AI coding CLIs that a package manager does not own.

- Non-dry-run: `codex update`, `opencode upgrade`, `cursor-agent update`
- Skips when the command's real path belongs to a package manager (npm, Bun, pnpm, Homebrew, mise, the system's; on Windows also Scoop, winget, and Chocolatey), because that manager updates it. A Homebrew cask is updated only when the run upgrades casks; otherwise the skip reason names `--brew-mode casks`. The path of a wrapper script says nothing, so its tool's updater decides.
- `codex update` failing with "Could not detect the Codex installation method" is a skip.

## 9) Self-Update

- The canonical self-update repo is fixed to `amanthanvi/updates`.
- Official distribution/update for `updates` itself is GitHub Releases only. No third-party package-manager channel is supported for `updates` in `v2.0.0`.
- If `UPDATES_SELF_UPDATE_REPO` is set, the CLI **MUST** error with exit code `2`.
- Required official release assets:
  - `updates`
  - `updates-windows.zip`
  - `updates-release.json`
  - `SHA256SUMS`
- `updates-release.json` is the canonical self-update manifest for both Unix and Windows. Required fields:
  - `version`
  - `source_repo`
  - `channel`
  - `bootstrap_min`
  - `windows_asset`
  - `unix_asset`
  - `checksum_asset`
- Normal eligible runs throttle the GitHub release metadata check to at most once every 24 hours using a best-effort local cache:
  - `${XDG_CACHE_HOME}/updates` when `XDG_CACHE_HOME` is set
  - `${HOME}/Library/Caches/updates` on macOS otherwise
  - `${HOME}/.cache/updates` on Linux/WSL otherwise
  - `%LOCALAPPDATA%\updates` on native Windows
- The cache stores only release-check metadata (`checked_at`, `latest_tag`) and is ignored if missing or invalid. Cache contents are untrusted scheduling hints: a cached tag never bypasses live release metadata, immutability, digest, checksum, or manifest verification before an update is applied.
- Passing `--self-update` forces a live metadata refresh even when the cache is fresh.
- On Unix, when the installed script's directory is not writable, only an explicit `--self-update` replaces it, after a warning that `sudo` may ask for a password. Any other run warns that a new version is available and how to install it, and downloads nothing.
- Self-update is skipped when:
  - `--no-self-update` or `UPDATES_SELF_UPDATE=0`
  - `--dry-run` mode
  - `CI` environment variable is set
  - Running from a git checkout (development)
  - Installed as a symlink
  - Read from standard input, for example `bash -s < updates`
- Eligible releases **MUST** be published (`draft=false`, `prerelease=false`), immutable, and expose GitHub asset `digest` values for the required assets.
- Verification flow:
  - download the required assets
  - verify each download against the GitHub release-asset `digest`
  - verify the platform artifact against `SHA256SUMS`
  - verify `updates-release.json` against the requested tag, canonical repo, schema, and expected asset names
  - verify the installed payload version before re-exec/relaunch
- Unix/macOS/Linux/WSL self-update:
  - download `updates`
  - run the download with `--version`; one that does not run and report the new version is discarded
  - if another run installed the same or a newer version meanwhile, keep that one
  - copy the download next to the installed script and rename it into place, in one `sudo` command (`sudo -n` with `-n`) when that directory is not writable; if either step fails, the copy is removed and the installed script stays
  - re-exec once, guarded by `UPDATES_SELF_UPDATED=1`
- Native Windows self-update is supported only for official standalone installs rooted at `%LOCALAPPDATA%\Programs\updates`.
- `install-windows.ps1` creates the official native Windows standalone layout from the authenticated published `updates-windows.zip` release asset, or from a local `-SourceZip`/repository `-SourceRoot` for verification. `-SourceZipSha256` authenticates a local ZIP; v2.1 permits omission with a prominent trust warning as a compatibility bridge.
- Native Windows standalone layout:
  - `updates.cmd`
  - `updates.ps1`
  - `install-source.json`
  - `current.txt`
  - `previous.txt`
  - `versions/<semver>/manifest.json`
  - `versions/<semver>/updates-main.ps1`
- `install-source.json` is the canonical Windows authorization record. Required fields:
  - `kind=standalone`
  - `channel=github-release`
  - `source_repo=amanthanvi/updates`
  - `scope=user`
  - `installed_version`
- `installed_version` identifies the newest payload that completed installation and validation. It does not assert that `current.txt` already activates that payload; a recoverable failure may leave the prior active pointer in place while the receipt records the newer fully installed payload.
- Native Windows self-update additionally requires:
  - a valid `install-source.json`
  - a user-writable install root proven by a real create/delete probe
  - a non-symlink, non-git-checkout, non-mixed/manual partial install
- On native Windows, an install counts as a git checkout when Git tracks its `updates.ps1`. One that only sits below another repository, such as a versioned home folder, does not.
- Native Windows apply flow:
  - validate receipt + release metadata
  - download and verify `updates-windows.zip`, `updates-release.json`, and `SHA256SUMS`
  - stage the complete version directory on the target filesystem
  - validate payload structure, containment, embedded version, and `bootstrap_min`
  - run the staged payload with `--version`; one that does not start and report the new version is discarded
  - atomically commit the receipt (self-update never rewrites `updates.cmd` or `updates.ps1`; the installer does)
  - preserve the actually runnable version in `previous.txt`
  - atomically switch `current.txt` last, then relaunch once with `UPDATES_SELF_UPDATED=1`: start the installed `updates.ps1` in `pwsh` directly (not through `updates.cmd`, so `cmd.exe` cannot reinterpret `&`, `%`, `^`, or quotes) with the same arguments, each passed unchanged, and the same current directory, console, and standard streams, and return its exit code
- An existing `versions\<semver>` folder is reused only when it is byte-identical to the verified payload. Otherwise it is moved aside, replaced, and restored if the replacement fails; `install-windows.ps1` does the same.
- Any receipt, trust, digest, checksum, manifest, extraction, staging, or relaunch failure leaves the current version active and prints a warning. If the new version cannot be started, `current.txt` returns to the version that was running, `previous.txt` to its earlier value, and the run continues. The run stays non-fatal unless another selected module fails.

## 10) Security & Privacy

- **Secrets:** No secrets are stored or required. Self-update uses unauthenticated GitHub API calls.
- **Supply chain:** Self-update is fixed to first-party GitHub Releases. Eligible releases must be immutable and publish `updates-release.json`, `SHA256SUMS`, and required assets with GitHub asset `digest` values. Unix verifies the script before re-exec; Windows verifies receipt, manifest, payload structure, and staging before relaunch.
- **PII:** No user data is collected or transmitted.
- **Abuse cases:**
  - Malicious or tampered GitHub release asset: mitigated by immutable releases, GitHub asset digests, `SHA256SUMS`, manifest validation, and HTTPS.
  - pip parallel upgrades retain separate package logs; replay happens as each worker completes.
  - `--pip-force` is explicitly opt-in and documented as unsafe.
  - Untrusted current directory: on Unix, Python and pip run from `/`, so a checkout cannot supply modules to them or appear as an installed package.
- **Privilege escalation:** `updates` uses `sudo` for Linux system package upgrades and, only with an explicit `--self-update`, to replace a copy installed in a directory you cannot write to. `mas` runs `sudo` itself. Native Windows self-update never elevates; unknown or non-writable layouts warn and skip.

## 11) Reliability & Failure Modes

### 11.1 Failure modes table

| Failure                                 | Detection                       | User impact         | System behavior                  | Recovery                     | Blast radius                  |
| --------------------------------------- | ------------------------------- | ------------------- | -------------------------------- | ---------------------------- | ----------------------------- |
| Module dep missing (auto)               | `command -v` / command probe    | Module skipped      | Return `2`, continue             | None needed                  | Single module                 |
| Module dep missing (`--only`)           | `command -v` / command probe    | Error message       | Return `1`, module fails         | Install the dep              | Single module                 |
| Module command fails or cannot start    | Non-zero exit                   | Module marked FAIL  | Continue (or stop if `--strict`) | Re-run or fix manually       | Single module                 |
| Self-update download fails              | HTTP/tool non-zero              | Warning printed     | Continues without update         | Re-run later                 | None                          |
| Self-update digest/checksum mismatch    | Digest or SHA256 compare        | Warning printed     | Continues without update         | Report issue                 | None                          |
| Windows install receipt missing/invalid | Receipt validation              | Warning printed     | Continues without update         | Reinstall from official zip  | None                          |
| Self-update manifest/payload invalid    | Manifest/schema/structure check | Warning printed     | Continues without update         | Report issue / reinstall     | None                          |
| Network unreachable                     | Tool-specific timeout           | Module fails        | Continue                         | Fix network, re-run          | Affected modules              |
| Config file parse error                 | Line parser rejects a value     | Warning printed     | Continues with defaults          | Fix `~/.updatesrc`           | All config values             |
| Disk full                               | Write fails                     | Module fails        | Continue                         | Free space                   | Affected module               |
| SIGINT / Ctrl+C / Ctrl+Break received   | Trap / console handler          | Interrupted message | Exit `130`                       | Re-run                       | Current module may be partial |

### 11.2 Retries/timeouts

- Self-update: no automatic retries, except that native Windows tries each release asset download up to three times, one second apart. Metadata checks are throttled with a 24-hour cache; explicit `--self-update` bypasses the cache.
- Module commands: no retries, except in `node` (§8.6). Other modules run the underlying tool once; if it fails, the module fails.
- No circuit breakers (modules are independent and run sequentially).

## 12) Observability

- **Logging:** `--log-level` controls verbosity (error/warn/info/debug). `--log-file` persists output.
- **What not to log:** No PII, no environment variable values, no file contents.
- **Metrics:** JSONL events include per-module timing (`seconds` field) and overall `total_seconds`.
- **Alerts:** Not applicable (CLI tool, not a service). Users can parse JSONL `summary` events for CI alerting.
- **Debugging:**
  - `--log-level debug` prints the commands that update something before they run, prefixed with `+`. It does not print the commands of self-update, and shows non-guarded Bash pip upgrades as `python: installing <package>`. Read-only queries may be missing.
  - `--json` provides structured events for programmatic analysis.
  - Self-update logs detailed skip reasons at debug level.

## 13) Rollout, Migration, Compatibility

### 13.1 v0.9.0 deprecation release

Ship all v1.0 features (config file, `--json`, new modules, `--brew-mode`, `--log-level`, `--pip-force`, `-n`) with:

- Old flags still accepted.
- Each use of a deprecated flag prints `WARN: --<old-flag> is deprecated; use <new-flag> instead`.
- No behavior change — deprecated flags map to their replacements internally.

### 13.2 v1.0.0 stable release

- Remove all deprecated flags. Using them produces `ERROR:` and exit code `2`.
- CLI contract is frozen.

### 13.3 Flag migration table

| v0.x flag                        | v1.0 replacement      | Notes                                          |
| -------------------------------- | --------------------- | ---------------------------------------------- |
| `--brew-casks`                   | `--brew-mode greedy`  | Matches v0.x default (`--brew-greedy` enabled) |
| `--no-brew-casks`                | `--brew-mode formula` |                                                |
| `--brew-greedy`                  | `--brew-mode greedy`  |                                                |
| `--no-brew-greedy`               | `--brew-mode casks`   | Disables greedy but keeps casks                |
| `-q`, `--quiet`                  | `--log-level warn`    |                                                |
| `-v`, `--verbose`                | `--log-level debug`   |                                                |
| `--python-break-system-packages` | `--pip-force`         |                                                |

### 13.4 v2.0.0 breaking release

- Add native Windows support via `updates.cmd` and `updates.ps1`.
- Remove `UPDATES_SELF_UPDATE_REPO`; setting it **MUST** produce `ERROR:` and exit `2`.
- Official install/update for `updates` itself is GitHub Releases only.
- Native Windows self-update works only for official standalone installs with a valid `install-source.json` receipt.

## 14) Development & QA

### 14.1 Lint / test commands

- Lint: `./scripts/lint.sh` (runs `bash -n`, `shellcheck`, `shfmt -d`).
- Tests: `./scripts/test.sh [--jobs N] [FILTER]` (runs the Unix suites through `tests/run_cases.py`, and the native Windows suite when available; exits `5` if no case matches; requires `python3` with public `packaging` or pip's vendored packaging module available).
- Windows tests: `./tests/test_windows_native.ps1 [-Jobs N] [-Filter REGEX]`. This is the check that has to pass on Windows. There, `./scripts/test.sh` needs Git Bash: it skips the execution suite, which needs Unix terminals, runs the other Unix cases, and then runs the Windows suite, and it succeeds only if both do. The Unix cases are not expected to pass on Windows: many need Unix signals, paths, or terminals.
- Cases run side by side, by default one per CPU. `UPDATES_TEST_JOBS` sets another number; `1` runs them one at a time. Each case has its own temp folder, home folder, cache, and lock. A run fails if a case fails, crashes, stops early, hangs, or does not run, and its summary gives the number of cases that ran and the number registered.
- Release guards: `bash ./tests/test_release.sh` (isolated temporary repositories and paths).
- Tests use temporary `PATH` stubs to avoid modifying the developer's machine.

### 14.2 Test plan

- **Unit/integration (stub-based):**
  - Existing tests for brew, node, python, linux, shell, mas, macos, self-update.
  - New stubs for: winget, bun, uv, mise, go, repos modules.
  - Config file parsing tests (precedence, unknown keys, `--no-config`).
  - `--brew-mode` enum validation tests.
  - `--log-level` output filtering tests.
  - `--json` JSONL output validation (parse each line as JSON in tests).
  - `UPDATES_SELF_UPDATE_REPO` error tests (`v2.0.0`).
- Native Windows contract tests for receipt validation, relaunch guard, and self-update artifact verification.
  - Doctor healthy/warning/failure, offline, JSONL-purity, exit-code, and no-mutation cases on both runtimes.
  - Windows Claude/Pi missing dependency, `--only`, dry-run, success, failure, strict, and JSON cases.
  - Release invariant, unsafe output, dirty tree, existing tag, verification failure, and annotated-tag cases.
- **Edge cases:**
  - No `GO_BINARIES` and no binaries from `go install` (go module skips).
  - `--json` + `--log-file` interaction.
  - `--only` with new module names.
  - UTF-8 BOM config files.
  - `HOME` unset with `USERPROFILE` present on Windows.
- **Not in scope for the v2.0.0 suite:**
  - Real-tool integration tests (would require installing all tools).
  - Full matrix of third-party tool installs on Windows.

### 14.3 Acceptance criteria (Given/When/Then)

1. **Given** a macOS machine with brew, node, python, uv, mise, go, pipx, rustup, claude, pi installed, **when** `updates` runs, **then** all detected modules execute successfully and summary shows `fail=0`.
2. **Given** `--dry-run`, **when** any module runs, **then** no mutating commands are executed.
3. **Given** `--json`, **when** `updates` runs, **then** stdout contains only valid JSONL and stderr contains human output.
4. **Given** `~/.updatesrc` with `SKIP_MODULES=python` and CLI flag `--only python`, **then** CLI flag wins and python module runs.
5. **Given** `--brew-mode greedy`, **when** brew module runs, **then** `brew upgrade --greedy` is called.
6. **Given** `GO_BINARIES="golang.org/x/tools/gopls"` in config, **when** go module runs, **then** `go install golang.org/x/tools/gopls@latest` is called.
7. **Given** a deprecated flag (e.g., `--verbose`) in 0.9.0, **when** used, **then** a `WARN:` deprecation message is printed and the flag maps to `--log-level debug`.
8. **Given** a deprecated flag in 1.0.0, **when** used, **then** `ERROR:` is printed and exit code is `2`.
9. **Given** an official native Windows standalone install with a valid receipt, **when** `updates --self-update` finds a newer immutable release, **then** it verifies `updates-windows.zip`, `updates-release.json`, and `SHA256SUMS`, flips `current.txt`, and relaunches once.
10. **Given** `UPDATES_SELF_UPDATE_REPO` is set, **when** `updates` runs, **then** it prints `ERROR:` and exits `2`.
11. **Given** native Windows receives `Ctrl+C` or `Ctrl+Break`, **when** `updates` is interrupted, **then** it exits `130`.
12. **Given** `--doctor`, **when** checks run offline, **then** no network or filesystem mutation occurs and findings determine exit `0`/`1` as specified.
13. **Given** an upgrade fails at any Windows commit boundary, **when** the launcher runs again, **then** the previously active payload remains runnable.

## 15) Releases

Versioning:

- SemVer, tagged as `vX.Y.Z`.
- Script version is `UPDATES_VERSION="<version>"` inside `updates`.
- Windows payload version is `$script:UpdatesVersion = '<version>'` inside `updates-main.ps1`.
- Windows payload manifests and `updates-release.json` **MUST** carry the same release version as the Git tag.

Invariants (enforced in CI/release):

- Tag version `vX.Y.Z` **MUST** match `UPDATES_VERSION="X.Y.Z"`.
- Tag version `vX.Y.Z` **MUST** match `$script:UpdatesVersion = 'X.Y.Z'`.
- Tag version `vX.Y.Z` **MUST** match `updates-release.json` `version`.
- `CHANGELOG.md` **MUST** contain a header `## [X.Y.Z]` for the release.
- The default `$Version` in `install-windows.ps1`, `$version` in `README.md`, and the title of this document **MUST** name the release version.
- Published GitHub Releases **MUST** include `updates`, `updates-windows.zip`, `updates-release.json`, and `SHA256SUMS`.
- Published GitHub Releases **MUST** be immutable before they are eligible for runtime self-update.
- Required release assets **MUST** expose GitHub `digest` values and pass local verification before publish.
- The release workflow **MUST** refuse a tag whose commit has no successful CI run on `main`.

Maintainer workflow:

- `./scripts/release.sh X.Y.Z` (validates invariants, runs lint/tests, creates annotated tag).
- Local release orchestration and the GitHub release workflow **MUST** call the same `release_validate_invariants` implementation.
- Create a draft release, upload `updates`, `updates-windows.zip`, `updates-release.json`, and `SHA256SUMS`, verify uploaded asset digests, then publish.
- Post-publish, download the assets and verify them again, then run `gh release verify <tag>` and `gh release verify-asset <tag> <artifact-path>`.

## 16) Internal Structure

The Unix Bash entrypoint uses navigable section markers for organization:

```bash
grep '^# SECTION:' updates
```

Sections: globals, output, colors, platform, registry, utilities, self-update, doctor, cli, selection, modules, versions, runner.

Native Windows uses:

- `install-windows.ps1` as the official standalone layout installer
- `updates.cmd` as the thin launcher
- `updates.ps1` as the stable bootstrap
- `versions/<semver>/updates-main.ps1` as the mutable payload
- `install-source.json`, `current.txt`, and `previous.txt` as the standalone update state

### Config helpers

- `config_set_bool <CONFIG_KEY> <value> <VARIABLE>` — validates and sets boolean config values. Used by `read_config()`.

### File size convention

The Unix `updates` script exceeds the project's 500-line guideline. This is an intentional exception: the Unix single-file distribution model (self-update downloads one file, `make install` copies one file) makes multi-file splitting impractical there. Native Windows intentionally uses a small bootstrap plus versioned payload directories instead of a single mutable file.

## 17) Decision Log

| Date       | Decision                                                           | Alternatives                         | Rationale                                                   | Consequences                                                                             |
| ---------- | ------------------------------------------------------------------ | ------------------------------------ | ----------------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| 2026-02-07 | Full CLI surface frozen at 1.0                                     | Partial freeze (flags only)          | Users need confidence the contract is stable                | Must bump major version for any removal/rename                                           |
| 2026-02-07 | `--brew-mode` enum replaces 3 booleans                             | Keep booleans, add short aliases     | Single flag is clearer; reduces flag sprawl                 | Breaking change; needs 0.9.0 deprecation period                                          |
| 2026-02-07 | `--log-level` replaces `--quiet`/`--verbose`                       | Keep both pairs                      | More granular; standard pattern                             | Breaking change                                                                          |
| 2026-02-07 | `--pip-force` replaces `--python-break-system-packages`            | Keep long name                       | Too verbose; confusing for users                            | Breaking change                                                                          |
| 2026-02-07 | `-n` = `--non-interactive`                                         | `-n` = `--dry-run` (make convention) | Matches apt/apt-get convention                              | `--dry-run` has no short alias                                                           |
| 2026-02-07 | JSONL to stdout, human to stderr                                   | JSON replaces human; JSON to file    | Allows piping + visual progress simultaneously              | `--log-file` captures stderr (human) only                                                |
| 2026-02-07 | Full JSONL event stream (start/log/upgrade/warn/error/end/summary) | Summary-only JSON                    | Maximum fidelity for automation                             | More complex to implement; verbose output                                                |
| 2026-02-07 | `~/.updatesrc` as a flat `KEY=value` config file                  | TOML, XDG config dir                 | Minimal format; easy to parse across Bash and PowerShell    | No structured nesting; flat keys only                                                    |
| 2026-02-07 | Config < flags (flags always win)                                  | Config < env < flags                 | Simpler model; env vars are separate concern                | Users can't override config via env (use flags)                                          |
| 2026-02-07 | New modules: uv, mise, go                                          | Also docker                          | Docker pulls are slow/large; poor fit for quick update tool | Can add docker in a minor if demand exists                                               |
| 2026-02-07 | Go module reads module list from config                            | Auto-detect from binaries            | Can't reliably infer module path from binary name           | Requires user to maintain GO_BINARIES list (module paths; versions default to `@latest`) |
| 2026-02-07 | uv: self update + tool upgrade --all                               | Tool upgrade only                    | uv's self-update is fast and safe                           | Touches uv's own binary                                                                  |
| 2026-02-07 | mise: self-update + upgrade                                        | Also plugins upgrade                 | Keeps scope minimal; plugins update implicitly              | Users with stale plugins must update manually                                            |
| 2026-02-07 | `--full` runs uv/mise/go too                                       | Keep `--full` system-only            | "One command" should mean everything possible               | `go` still needs `GO_BINARIES` configured                                                |
| 2026-02-07 | SHA256 sufficient for self-update (no cosign/GPG)                  | Add cosign verification              | Adds complexity + dependency; HTTPS+SHA256 is pragmatic     | Weaker supply-chain guarantee                                                            |
| 2026-02-07 | 0.9.0 deprecation release, then 1.0.0                              | Direct to 1.0; incremental 0.9.x     | Gives users a migration window for renamed flags            | Two releases to manage                                                                   |
| 2026-02-07 | Test bar: current level + new module stubs                         | Full split suite + Linux CI          | Practical for a single-maintainer project                   | No Linux CI; limited edge-case coverage                                                  |
| 2026-04-26 | Native Windows support ships in v2.0.0                            | Keep Windows out of scope            | Cross-platform coverage now includes first-class Windows    | Requires PowerShell bootstrap + Windows contract suite                                   |
| 2026-04-26 | Self-update source fixed to `amanthanvi/updates`                  | Keep repo override env var           | Stronger trust model; less ambiguous support surface        | `UPDATES_SELF_UPDATE_REPO` removal is a breaking change                                  |
| 2026-04-26 | `updates` distribution remains GitHub Releases only               | Publish to third-party managers      | Lowest-friction official channel; simpler trust boundary    | No first-party npm/PyPI/Winget/etc. channel for `updates` itself in v2.0.0              |
| 2026-04-26 | Windows uses receipt-gated standalone self-update                 | Delegate to package managers         | Avoids overwriting unknown installs; first-party ownership  | Manual copies and non-official layouts skip self-update                                  |
| 2026-04-26 | Immutable releases + asset digests required for runtime updates   | SHA256 only                          | Stronger supply-chain guarantees without adding local deps  | Release pipeline must verify/publish in a stricter order                                 |
| 2026-11-11 | Last `--only` wins; empty `--only`/`--skip`/`--log-file` exit `2` (v2.3.0) | Keep accumulating; ship in 3.0.0 | Neither behavior was documented; the change can only run fewer modules; invalid values already exit `2` (§3.1, §3.2); rule recorded in §3.7 | Minor release; CHANGELOG gives migration advice (`--only a,b`) |
| 2026-12-23 | `--check` is a separate mode with exit `3` (v2.4.0)              | Network queries in `--dry-run`; exit `0` with output only | `--dry-run` stays fast, offline, and exact about commands; scripts need to tell "updates" from "failed" | New exit code, only with a new flag |
| 2026-12-23 | Changes come from comparing inventories (v2.4.0)                 | Parse each tool's upgrade output     | Local lists are stable and also show dependencies and partial failures | Two extra local queries per module |
| 2026-12-23 | Detect Go binaries from embedded build info (v2.4.0)             | Keep `GO_BINARIES` only (2026-02-07) | `go version -m` gives the package path and a checksum, so nothing is guessed | `GO_BINARIES` becomes optional |
| 2026-12-23 | A second run fails instead of waiting (v2.4.0)                   | Queue it; exit `0`                   | A stuck run would otherwise pile up scheduled ones unnoticed | Schedulers see exit `1` |
| 2026-12-23 | `claude` follows the user's channel; `CLAUDE_CHANNEL` overrides (v2.3.1) | Keep `claude install latest` | Respects a deliberate `stable` choice and package-manager installs | Reverses the v2.2.1 default; one config key restores it |
| 2026-12-23 | `skills` updates global skills through an installed CLI only (v2.3.1) | Keep project scope and the `npx` fallback on | A machine-wide run should not edit the current project or download a tool nobody installed | `SKILLS_PROJECT=1` and `SKILLS_NPX=1` restore both |
| 2026-12-23 | Self-update keeps using `sudo` for system-wide installs (v2.3.1) | Warn and ask for a manual update | The tool exists to remove manual update steps | The new copy is tested before it replaces the old one |
| 2026-12-24 | Self-update uses `sudo` only with `--self-update` (v2.6.0, reverses the v2.3.1 decision) | Keep using `sudo` on every run | An unexplained password prompt is alarming, and with cached credentials a root-owned file was replaced without asking | System-wide copies no longer update on ordinary runs; those say what to do |
| 2026-12-24 | `--only python` upgrades the active virtual environment (v2.6.0, narrows the v2.3.1 skip) | Skip under `--only` too | Naming the module is an explicit request, and the warning names the environment | Default runs still never touch a project |
| 2026-12-23 | `brew cleanup` is off by default (v2.5.0)                         | Keep it on                           | It took seconds on every run, and Homebrew already cleans up what it upgrades | Old downloads can stay until Homebrew's own 30-day cleanup; `BREW_CLEANUP=1` in `~/.updatesrc` restores it |

## 18) Assumptions, Open Questions, Risks

### Assumptions

- Users install and manage dependencies (brew, ncu, winget, bun, uv, mise, etc.) themselves.
- Bash `/bin/bash` is available on macOS/Linux/WSL and PowerShell 7 (`pwsh`) is available on native Windows.
- GitHub Releases remain available and free for self-update checks.
- GitHub release assets continue to expose `digest` metadata through the REST API.
- `uv self update`, `bun upgrade`, and `winget upgrade` remain stable subcommands/options.

### Open questions

- None (current behavior: in `--json` mode, `--log-file` captures the human stderr stream; JSONL remains on stdout).

### Risks

| Risk                                                                      | Likelihood | Impact | Mitigation                                                               |
| ------------------------------------------------------------------------- | ---------- | ------ | ------------------------------------------------------------------------ |
| Bash 3.2 compatibility issues with new Unix-side features                 | Medium     | High   | Test on macOS system Bash explicitly                                     |
| Windows console close/terminate paths do not always map cleanly to `143`  | Medium     | Medium | Guarantee `130`; keep `143` cooperative-only and best-effort on Windows  |
| `uv self update`, `bun upgrade`, or `winget upgrade` changes behavior     | Low        | Medium | Pin to known-good behavior; skip gracefully on failure                   |
| Release published without required immutability/digests/assets            | Low        | High   | Draft-upload-verify-publish flow; post-publish `gh release verify` gates |
| JSONL format changes needed post-2.0                                      | Low        | High   | Design events to be additive; consumers ignore unknown fields            |
