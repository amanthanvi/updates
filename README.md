# updates

A small, modular CLI to update common macOS, Linux, WSL, and Windows tooling.

It runs as one Bash script on macOS, Linux, and WSL, and on PowerShell 7 via `updates.cmd` on native Windows. Flags, module names, exit codes, and JSON events stay stable across v2.

This script can be disruptive (it updates global environments). Use `--dry-run` and scope with `--only` / `--skip`.

## Spec

See `SPEC.md` for the full CLI/module contract, exit codes, and release invariants.

## Install

Using the Makefile (macOS/Linux/WSL):

```bash
make install
# Recommended (user-writable, so updates can update itself without sudo):
# make install PREFIX=$HOME/.local
# or: make install PREFIX=/opt/homebrew
```

Manual install (macOS/Linux/WSL):

```bash
chmod +x ./updates
sudo mkdir -p /usr/local/bin
sudo install -m 0755 ./updates /usr/local/bin/updates
```

Native Windows (PowerShell 7):

```powershell
$version = '2.6.0'
$installer = Join-Path $env:TEMP 'install-updates-windows.ps1'

Invoke-WebRequest -UseBasicParsing "https://raw.githubusercontent.com/amanthanvi/updates/v$version/install-windows.ps1" -OutFile $installer
pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File $installer -Version $version

& "$env:LOCALAPPDATA\Programs\updates\updates.cmd" --version
```

The installer downloads and authenticates the official `updates-windows.zip` GitHub Release asset before laying out `updates.cmd`, `updates.ps1`, versioned payload files, `current.txt`, `previous.txt`, and `install-source.json` under `%LOCALAPPDATA%\Programs\updates`. For a local ZIP, pass `-SourceZip .\updates-windows.zip` and preferably `-SourceZipSha256 <sha256>`; v2.1 accepts an unhashed local ZIP with a prominent trust warning as a compatibility bridge. The installer does not modify PATH.

The receipt's `installed_version` records the newest payload that finished installation and validation. It may temporarily differ from `current.txt` when activation fails safely and the previously active payload remains runnable.

## Usage

```bash
updates
updates --check
updates --dry-run
updates --only brew,node --brew-mode formula
updates --only linux -n
updates --only winget,node,bun
updates --only skills -n
updates --full
updates --skip python --log-file ./updates.log
updates --json -n --no-self-update --log-level warn
updates --doctor
updates --doctor --json
```

Example output (trimmed):

```text
Starting updates...
==> brew START
Homebrew 🍺
brew: brew update
...
==> brew END (OK) (32s)
...

Results
  ✓ brew     32s  1 changed
  ✓ repos    34s  1 warning
  ✗ bun       0s  bun update -g exited 1: error: ConnectionRefused
  – not installed: mise

Changed (1)
  brew: jq 1.7 -> 1.8

Warnings (1)
  repos: git: ~/GitRepos/aman-opencode-setup: worktree has uncommitted changes

==> SUMMARY ok=2 skip=1 fail=1 total=66s failures=bun
ERROR: Completed in 66s with failures: bun
Retry just the failures: re-run the same command with --only bun
```

After `Results`, a `Changed` list shows every package whose version changed, such as `brew: jq 1.7 -> 1.8`.

The `Results` recap lists every module with its duration, how many versions changed, and why it was skipped or failed, then repeats any warnings that scrolled past. Tools you do not have share one line. After `--strict` or Ctrl+C (macOS/Linux) it also names the modules that never ran. It is human-only (never in JSONL) and uses ASCII `ok`/`FAIL`/`skip` markers with `--no-emoji` (and on native Windows unless the console is UTF-8). `--log-level warn` shows only failures, and `error` hides it. On Unix with a color TTY, commands that change state are bold and internal checks are dim.

See what is outdated without installing anything:

```text
$ updates --check
  brew      2 outdated
              jq 1.7 -> 1.8
              fzf 0.75.0 -> 0.76.0
  node      up to date
  claude    can't tell (claude has no command that only checks)
==> CHECK packages=2 outdated=1 current=1 unknown=1 skip=0 fail=0
```

`--check` exits `0` when everything is current, `3` when there are updates, and `1` when a check failed. Linux package managers answer from their last index refresh, because refreshing it needs root.

List available modules:

```bash
updates --list-modules
```

Show help:

```bash
updates --help
```

## Modules

Modules are auto-detected: if the underlying command isn’t installed, the module is skipped (unless you used `--only`, in which case it’s an error).

- `brew`: update/upgrade Homebrew formulae (+ casks when enabled via `--brew-mode casks` / `--brew-mode greedy` / `--full`). Homebrew cleans up the formulae it upgrades; use `--brew-cleanup`, or put `BREW_CLEANUP=1` in `~/.updatesrc`, to run a full `brew cleanup` every time, for example if you set `HOMEBREW_NO_INSTALL_CLEANUP`
- `shell`: update Oh My Zsh and custom git plugins/themes (auto-detected; detached, missing-upstream, or dirty tracked repos warn and skip)
- `repos`: pull Git repos under `~/GitRepos` (`aman-*-setup` by default; choose others with `REPOS_PATTERNS`; only clean tracked branches are pulled)
- `linux`: upgrade Linux system packages (auto-detects `apt-get`/`dnf`/`yum`/`pacman`/`zypper`/`apk`)
- `winget`: upgrade installed Windows packages/apps via `winget` (Windows only)
- `node`: plan global npm upgrades via npm-check-updates, verify each candidate against the active Node runtime with npm's engine-strict dry-run, then install compatible candidates one at a time (initializes fnm first when available, with NVM fallback, on macOS/Linux); packages that `npm link` ties to a local folder are left alone
- `bun`: upgrade Bun global packages everywhere; native Windows only self-updates the Bun CLI when it appears standalone-installed
- `python`: upgrade global/user Python packages via a resolved launcher (`py -3`, `python`, then `python3`); externally-managed Bash environments use a guarded user-site path; packages installed with `pip install -e` are left alone; skipped while a virtual environment is active, unless you pass `--only python` to upgrade that environment
- `uv`: update uv-managed tools everywhere; native Windows only self-updates uv when it appears standalone-installed
- `mas`: upgrade Mac App Store apps via `mas` (disabled by default; enable with `--mas-upgrade` or `--full`)
- `pipx`: upgrade pipx-managed apps via `pipx upgrade-all`
- `rustup`: update Rust toolchains via `rustup update`
- `gh`: upgrade GitHub CLI extensions via `gh extension upgrade --all`
- `claude`: update Claude Code via `claude update`, on the release channel you chose there; `CLAUDE_CHANNEL=latest` or `stable` picks one explicitly
- `codex`, `opencode`, `cursor`: update those CLIs with their own updaters; skipped when a package manager such as npm or Homebrew installed them (Homebrew casks need `--brew-mode casks` or `--full`)
- `pi`: update the pi AI CLI and installed extensions via `pi update --all`
- `skills`: update global agent skills via `skills update --global`; `SKILLS_PROJECT=1` also updates the project in the current directory, and `SKILLS_NPX=1` runs the CLI through `npx` when it is not installed
- `mise`: update mise and upgrade installed tools (`mise self-update`, `mise upgrade`)
- `go`: update binaries you installed with `go install`, or the ones `GO_BINARIES` lists
- `macos`: list available macOS software updates via `softwareupdate -l` (disabled by default; enable with `--macos-updates` or `--full`)

Native Windows default-on modules: `winget`, `node`, `bun`, `python`, `uv`, `pipx`, `rustup`, `gh`, `claude`, `codex`, `opencode`, `cursor`, `pi`, `skills`, `go`.
On native Windows, `--full` selects every supported Windows module even if `SKIP_MODULES` in config would otherwise omit one; explicit `--skip` still wins.

Platform support summary:

| Module | macOS | Linux/WSL | Windows |
| --- | :---: | :---: | :---: |
| brew, shell, repos | Yes | Yes | No |
| linux | No | Yes | No |
| winget | No | No | Yes |
| node, bun, python, uv, pipx, rustup, gh, claude, codex, opencode, cursor, pi, skills, go | Yes | Yes | Yes |
| mas, macos | Yes | No | No |
| mise | Yes | Yes | Deferred |

Unsupported modules skip during default selection; explicitly selecting one with `--only` is a usage error.

## Scheduled runs

A scheduler starts jobs with a short `PATH`, so tools can seem to be missing, and missing tools are skipped. Set `PATH`, and use `--require` for the modules that must run, so that a missing tool fails the job. Use `-n`, because nobody can answer a prompt. If a run is still going, the next one stops with an error instead of overlapping.

cron (macOS or Linux), daily at 09:00. `--skip linux` leaves out the system packages, because nobody can type the `sudo` password; if you use Homebrew, add `brew` to `--require`. Cron mails you only what the job prints, which here is one line when a run fails:

```cron
PATH=/opt/homebrew/bin:/home/linuxbrew/.linuxbrew/bin:/usr/local/bin:/home/me/.local/bin:/usr/bin:/bin
0 9 * * * updates -n --skip linux --require node >"$HOME/updates.log" 2>&1 || echo "updates failed: see ~/updates.log"
```

systemd user timer (Linux):

```ini
# ~/.config/systemd/user/updates.service
[Service]
Type=oneshot
Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=%h/.local/bin/updates -n --skip linux --require node

# ~/.config/systemd/user/updates.timer
[Timer]
OnCalendar=daily
Persistent=true
[Install]
WantedBy=timers.target
```

Windows Task Scheduler:

```powershell
$action = New-ScheduledTaskAction -Execute "$env:LOCALAPPDATA\Programs\updates\updates.cmd" -Argument '-n --require winget'
Register-ScheduledTask -TaskName updates -Action $action -Trigger (New-ScheduledTaskTrigger -Daily -At 9am)
```

To be told about updates without installing them, schedule `updates --check` and act on exit code `3`.

## Doctor

`updates --doctor` diagnoses only local state. It performs no network access and no repair. Exit `0` means required checks passed (warnings are allowed), exit `1` means at least one integrity check failed, and exit `2` means usage or configuration was invalid. With `--json`, stdout remains JSONL-only and contains `doctor_check` plus one `doctor_summary` event.

## Configuration (`~/.updatesrc`)

`updates` optionally reads `~/.updatesrc` for defaults (CLI flags override; pass `--no-config` to ignore). The file is parsed as line-oriented `KEY=value`, tolerates a UTF-8 BOM, and resolves home via `HOME` or `USERPROFILE` on Windows.

Native Windows note: `PARALLEL` remains part of the shared config surface for the Bash implementation, but the PowerShell runtime warns and ignores it; explicit `--parallel <N>` is rejected on native Windows. So are `--brew-mode`, `--[no-]brew-cleanup`, `--[no-]mas-upgrade`, and `--[no-]macos-updates`, because their modules do not exist there.

Example:

```bash
# ~/.updatesrc
SKIP_MODULES=pipx,rustup
BREW_MODE=formula
BREW_CLEANUP=0
LOG_LEVEL=info
GO_BINARIES="golang.org/x/tools/gopls,github.com/go-delve/delve/cmd/dlv"
REPOS_PATTERNS=dotfiles,work/*
REPOS_RUN_SCRIPTS=0
REQUIRE_MODULES=brew,node
NODE_NPM_INSTALL_FLAGS="--legacy-peer-deps"
CLAUDE_CHANNEL=latest
SKILLS_PROJECT=1
SKILLS_NPX=1
```

`SKIP_MODULES` applies to runs without `--only`. A flag that turns a module on wins over it: `--mas-upgrade`, `--macos-updates`, and `--full` still run `mas` and `macos`.

You need `GO_BINARIES` only to choose which Go binaries to update; without it, `updates` finds the ones you installed with `go install`. Entries may be `module` or `module@version`. If `@version` is omitted, it defaults to `@latest`.

`REPOS_RUN_SCRIPTS=1` runs `scripts/update.sh` in each pulled repo that has one. With your own `REPOS_PATTERNS` it is off by default: turn it on only for repos you trust to run code on your machine.

`NODE_NPM_INSTALL_FLAGS` passes extra whitespace-separated flags to `npm install -g` in the `node` module, before the `--` package separator. Default is empty (no extra flags). This is useful when peer-dependency conflicts require a scoped flag such as `--legacy-peer-deps` without setting it globally in `~/.npmrc`.

## Prerequisites

Install what you actually use:

- `brew` (Homebrew)
- `git` (for the `shell` and `repos` modules)
- fnm-managed `npm`/`ncu` are preferred when `fnm` is available from `PATH`, `$FNM_DIR`, or `~/.local/share/fnm`; NVM remains the fallback when `$NVM_DIR/nvm.sh` or `~/.nvm/nvm.sh` exists. Direct `ncu` must support `--enginesNode`, otherwise `updates` falls back to `npx npm-check-updates`. Every returned candidate is also checked with npm's engine-strict dry-run; incompatible candidates warn and skip.
- `pwsh` (PowerShell 7) for native Windows support
- `winget` for the `winget` module on Windows
- `bun` for the `bun` module
- `uv`: https://github.com/astral-sh/uv
- `mas`: `brew install mas`
- `mise`: https://mise.jdx.dev
- `pipx`: `brew install pipx`
- `rustup`: from https://rustup.rs
- `gh` for the `gh` module
- `claude`, `codex`, `opencode`, or `cursor-agent` for the module of the same tool
- `pi` (npm-installed AI coding CLI) for the `pi` module
- `skills` CLI for the `skills` module (`npm install -g skills`), or `npx` with `SKILLS_NPX=1`. Under `-n`, skills refuses updates with critical security findings; run `skills update` yourself to review them
- `go` (for the `go` module)
- On Linux: a supported system package manager (`apt-get`, `dnf`, `yum`, `pacman`, `zypper`, or `apk`) and `sudo` (if not running as root)

## Development

Tests require `python3` with either public `packaging` or pip's vendored packaging module available; lint additionally requires `shellcheck` and `shfmt`. `tests/test_release.sh` exercises release guards in isolated temporary repositories.

```bash
./scripts/lint.sh
./scripts/test.sh            # every case, several at once
./scripts/test.sh node       # only cases with "node" in their name
./scripts/test.sh --jobs 1   # one at a time, for debugging
```

On Windows, the suite that counts is `pwsh ./tests/test_windows_native.ps1` (`-Filter REGEX`, `-Jobs 1`). `scripts/test.sh` runs it too, but first runs the Unix cases under Git Bash, and many of those are not expected to pass there.

## Notes / Safety

- This script updates _global_ environments (`npm -g`, `pip`), which can be disruptive.
- Use `--dry-run` first, and consider `--only`/`--skip` to control scope.
- Homebrew can pause after its upgrade table to request confirmation. Interactive runs retain this prompt and show a reminder; `updates -n` scopes `HOMEBREW_NO_ASK=1` to brew commands so unattended upgrades proceed without changing your shell or Homebrew configuration.
- On macOS/Linux, slow commands and discovery steps show their current phase and a progress message every 30 seconds with elapsed time. These messages follow `--log-level` (`info` or `debug`) and go to stderr with `--json`. In a foreground run they pause while your terminal is set up to read single keys or hidden input: a `[y/n]` prompt, a password, or a command that sudo runs through its own terminal. Every five minutes they also mention that the command may be waiting for input. Long updates have no automatic installation timeout; use Ctrl+C to cancel.
- Unix cancellation stops owned commands, the processes they started, and output helpers, cleans temporary resources, and exits `130` for SIGINT or `143` for SIGTERM. Foreground interactive commands retain terminal input. An interrupted package installation may be incomplete.
- Unix npm installation stderr and guarded pip installation output appear while commands run. Parallel pip packages keep separate logs and report completion as workers finish; background pip installations always disable prompts. `-n` also disables pip discovery and planning prompts.
- npm 12 blocks the install scripts of packages that are not on its `allow-scripts` list. `updates` then retries the install once with npm's suggested one-shot `--allow-scripts=...` list, so that they can run without changing persistent npm config.
- Node updates are filtered against the active Node runtime and installed per package. An unexpected incompatible or otherwise failed package does not prevent later compatible packages from being attempted, but still fails the node module.
- Git-backed `shell`/`repos` updates never infer tracking branches or alter local work. Detached HEADs, branches without upstreams, and dirty worktrees warn and skip; diverged histories and failed pulls/post-pull actions fail the module.
- These resilience changes preserve the public v2 CLI and JSONL contracts.
- Since `v2.0.0`, `updates` itself is distributed through GitHub Releases only. No third-party package manager channel is supported.
- Since `v2.0.0`, self-update is fixed to the canonical GitHub repo `amanthanvi/updates`; `UPDATES_SELF_UPDATE_REPO` is removed and setting it is an error.
- Official self-update artifacts are `updates`, `updates-windows.zip`, `updates-release.json`, and `SHA256SUMS`.
- Normal runs throttle GitHub release checks to about once every 24 hours using a small local cache under `XDG_CACHE_HOME`, `~/Library/Caches`, `~/.cache`, or `%LOCALAPPDATA%\updates`; explicit `--self-update` forces a live check. On macOS/Linux, a copy in a directory you cannot write to, such as `/usr/local/bin`, is replaced with `sudo` only when you pass `--self-update`; other runs say that a new version is available. Cached tags are untrusted hints and never replace live release, digest, checksum, or manifest verification before applying an update.
- Native Windows self-update works only for official standalone installs rooted at `%LOCALAPPDATA%\Programs\updates` with a valid `install-source.json` receipt. Manual file copies warn and skip instead of being overwritten.
- Homebrew casks are disabled by default; enable with `--brew-mode casks` or `--brew-mode greedy` (or `--full`). On macOS 26+, cask upgrades may be blocked unless your terminal app is allowed under **Privacy & Security → App Management** (e.g. Ghostty). If you see a system notification like “\<Terminal App\> tried modifying your system…”, enable App Management or rerun with `--brew-mode formula`.
- On WSL, updates apply to the Linux distro; native Windows updates require the native Windows entrypoints.
- Output uses ANSI colors when run in a TTY; disable with `--no-color` or `NO_COLOR=1`. When `--log-file` is used, colors are disabled to keep logs clean.
- If Python is externally-managed (PEP 668), Bash runs a guarded user-site upgrade by default: it lists user packages, dry-runs wheel-only plans, skips packages that would add packages absent from the user site, use source distributions, or violate installed requirements, re-checks the safe subset in one combined dry-run, installs only that set, then runs `pip check`. Pip must support `--dry-run --report` for the guarded path; missing support is an error under `--only` and a safe skip otherwise. Remaining `pip check` failures that were already present before install are warned after install instead of failing the guarded run. Guarded pip calls include `--break-system-packages` only when pip supports it. `--pip-force` skips the guard and uses pip's system-protection override (dangerous).

## Contributing

See `CONTRIBUTING.md`.

## License

MIT — see `LICENSE`.
