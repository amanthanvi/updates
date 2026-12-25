# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Changed

- The closing recap says how many versions each module changed, puts tools that are not installed on one line, and names the modules that never ran after `--strict`.
- On macOS and Linux, Ctrl+C prints the recap too: what finished, what was interrupted, and what never ran.
- A module that fails always prints an `ERROR:` line and emits a JSONL `error` event. For npm, Bun, pip, `git pull`, `go install`, and most tools on native Windows, it includes the tool's own reason, such as `bun update -g exited 1: error: ConnectionRefused`.
- `--log-level warn` keeps the failed modules and the retry hint at the end of a run. It used to drop both.
- `macos` says in the recap that it only listed updates. `python` no longer suggests the dangerous `--pip-force` on every run with a system-managed Python.
- On Linux and WSL, Homebrew casks are no longer upgraded unless you ask for it with `--brew-mode casks`, `--brew-mode greedy`, `--full`, or `BREW_MODE` in `~/.updatesrc`. The documentation said so and macOS already did this, but runs on Linux used `brew upgrade --greedy`.

### Fixed

- On macOS and Linux, stopping a run at the moment it starts a tool no longer leaves that tool or a progress helper running. The helper could go on printing `still running` and keep a pipeline open.
- On macOS and Linux, a run could keep printing `still running` until Ctrl+C after its command had finished, if the command ended just as one of these messages was due.
- `updates` read from standard input, as in `ssh host 'bash -s' < updates` or `curl ... | bash`, no longer replaces the `bash` program with a new release. Self-update is skipped there.
- On macOS and Linux, `updates` no longer runs a `json.py` or similar file from the folder you start it in. That happened even with `--dry-run`, and could make `node`, `python`, and self-update fail. An `.egg-info` folder there no longer blocks upgrades. The same goes for a copy of npm-check-updates or `skills` in that folder's `node_modules`, which `npx` ran, also with `--check`; `SKILLS_PROJECT=1` still uses the project's copy. With pyenv, asdf, or mise shims, a Python or Node version pinned in the current project no longer decides which one is upgraded.
- Self-update leaves a git checkout alone also when `git` is missing or refuses to read it, for example a clone that another user owns. It used to replace the script, including uncommitted edits.
- A self-update cache that cannot be written, for example after a run with `sudo`, no longer stops a run with an `mv: replace ...?` question or prints `Permission denied` on every run.
- A damaged check time in the self-update cache no longer ends every run before the first module, or switches release checks off for good. The cache is replaced, and `--doctor` reports it.
- `--self-update` warns when it cannot check for a new release, for example without a network connection. It used to say nothing, so the installed version looked current.
- `--doctor` no longer tells you to update a symlinked or read-only copy through a package manager, because `updates` is not in any.
- `--doctor` prints `FAIL`, not `FAiL`, in a Turkish locale.
- On Linux, a run without root and without `sudo`, as in many containers, skips the system packages and says why. Every run failed there, even a dry run. `--only linux` and `--require linux` still fail.
- When Codex, OpenCode, or Cursor is installed as a Homebrew cask, runs and `--check` say that casks need `--brew-mode casks` or `--full`. They claimed that Homebrew updates the tool, but a default run upgrades only formulae, so nothing updated it.
- On systems with dnf or yum, `--check` lists packages with long names and packages that replace others. It left them out, and could say `up to date` when they were the only updates. If the list cannot be read, the check now fails.
- On openSUSE, `--check` lists the available updates when zypper had to skip a repository, and says so. It used to fail and drop the list. It also says that its answer dates from the last `zypper refresh`.
- When git cannot inspect a repo, for example because its files belong to another user, `shell`, `repos`, and `--check` show git's reason.
- Oh My Zsh is listed by name in `--check` and in the list of what changed when `$ZSH` ends in a slash. The name was empty.
- On macOS and Linux, `go` fails, also under `--check`, when it cannot look up the newest version of a binary, for example offline or when its module is private or gone. It used to call that binary up to date.
- On macOS and Linux, `--check` lists a newer version of mise itself, and says "can't tell" for a Bun that updates itself, because Bun has no command that only checks. Both used to be up to date as soon as their packages were.
- On macOS and Linux, `bun` also upgrades a Bun that its installer put into the folder named by `BUN_INSTALL`. It used to look only in `~/.bun`, and said that such a Bun is not a standalone install.
- On macOS and Linux, `go` finds your binaries also when you run `updates` in a project that asks for a newer Go. It used to download that Go first, even under `--dry-run` and `--check`, and offline it said that no binaries are installed.
- On macOS and Linux, `go` shows Go's own error when Go cannot run, for example because of a stale `GOROOT`. It used to say that no binaries are installed.
- On macOS and Linux, `--check` lists an update of uv itself also with uv 0.10.12 and older.
- On macOS and Linux, `--check` still lists the `pipx` and `gh` updates it found when one app or extension cannot be checked. It used to show only the failure.
- On macOS and Linux, `--check` lists the updates of all Go binaries also when the newest version of one cannot be found, and names each binary that it could not check. It used to stop at the first one.
- On macOS and Linux, `--check` names the `GO_BINARIES` entries it cannot compare, such as ones that are not installed or pinned to another version. `go` used to be up to date as soon as one other entry was.
- On macOS and Linux, `--check` and the `Changed` list show the plain name of a Go binary that was built with a Go experiment, such as `tool` instead of `tool:_go1.25.7_X:nodwarf5`.
- On macOS and Linux, the `Changed` list includes updates of Rust toolchains named after a version, such as `1.95`.
- On macOS and Linux, the `Changed` list includes an update of rustup itself.
- On macOS and Linux, `updates` no longer makes rustup download a missing toolchain just to list versions, when you run it in a project whose `rust-toolchain.toml` asks for one.
- `make install` creates the target folder when it does not exist.
- Native Windows: `bun` works when Bun was installed with npm. `updates` picked npm's `bun.ps1`, which cannot be started as a program, so the module and `--check` failed on every run. For the same reason `node` now goes on to `npx` when an npm-check-updates installed with npm cannot be used.
- Native Windows: `node` leaves global packages alone that `npm link` ties to a local folder. It replaced the link with the release of the same name from the registry.
- Native Windows: `python` and its `--check` fail with pip's reason when pip cannot read its package index, for example offline or after a refused login. They said that everything was up to date. This needs pip 21.2 or later. When only one of several indexes cannot be read, both say so, because the list may be incomplete.
- Native Windows: `go` and its `--check` fail and name the binary when its newest version cannot be looked up, for example offline or for a private module. They called it up to date.
- Native Windows: `--check` no longer calls `bun` up to date when only its global packages were checked. For a Bun that updates itself it now says that Bun cannot check for its own update.
- Native Windows: `python` can upgrade packages in the user site of a Python that another package manager controls, such as one from uv or MSYS2. pip 23 and later refused every upgrade there. Packages outside the user site stay at their version.
- Native Windows: `python` shows pip's own error when it cannot list the installed packages.
- Native Windows: `skills` works when you start `updates` in a network or WSL folder such as `\\server\share`. It failed there. It also no longer runs a copy of `skills` from the current folder's `node_modules` through `npx`, except with `SKILLS_PROJECT=1`.
- Native Windows: `bun` also upgrades a Bun that its own installer put into the folder in `BUN_INSTALL`. It was skipped as not standalone.
- Native Windows: the list of changes and the `--json` `upgrade` events include an update of rustup itself, not only its toolchains.
- Native Windows: `--check` and the list of changes show the plain name of a Go binary that was built with a Go experiment, such as `tool` instead of `tool.exe: go1.25.7 X:nodwarf5`.
- Native Windows: a problem during self-update, such as a company proxy's login page instead of GitHub's answer or a temporary folder that cannot be created or deleted, no longer ends the run before any module starts. The run prints one warning and goes on.
- Native Windows: an empty or incomplete `install-source.json` no longer ends every run before any module starts. The run warns and goes on without self-update. An affected install cannot update itself to this version; run `install-windows.ps1` once, which also repairs the file.
- Native Windows: self-update replaces a version folder whose `manifest.json` lacks a field. Such a folder used to make every self-update to that version fail, after downloading it again each time.
- `install-windows.ps1` no longer reports a finished install as failed when something, such as a virus scanner, still uses its temporary folder.
- Native Windows: self-update works when the install path contains a curly apostrophe, as in `C:\Users\O’Neil`. An affected install cannot update itself to this version; run `install-windows.ps1` once.
- Native Windows: self-update works when the install is below a folder kept in Git, such as a home folder with dotfiles. It used to stop there without a word. An affected install cannot update itself to this version; run `install-windows.ps1` once.
- Native Windows: `--doctor` no longer calls an install folder writable when you may only read it.
- Native Windows: a run without network no longer warns about self-update every time, as on macOS and Linux. `--self-update` still warns.
- Native Windows: `"updates"` typed in quotes in cmd.exe finds its own folder instead of looking for `updates.ps1` in the current one. Self-update does not replace `updates.cmd`, so existing installs get this by re-running `install-windows.ps1`.
- `install-windows.ps1` resolves a relative `-SourceZip` or `-InstallRoot` from the current folder of the PowerShell session, not from the folder where the session started.
- `install-windows.ps1` says what is wrong, and exits `2`, when the `-SourceZip` file is missing or its receipt or manifest is incomplete. It used to end with a raw PowerShell error and exit `1`.
- Native Windows: the error about the removed `UPDATES_SELF_UPDATE_REPO` starts with `ERROR:` and, with `--json`, is also an `error` event. Self-update does not replace `updates.ps1`, so existing installs get this by re-running `install-windows.ps1`.

## [2.6.0] - 2026-12-25

### Changed

- On macOS and Linux, self-update uses `sudo` only when you pass `--self-update`, and says so before the password prompt. A copy in a directory you cannot write to, such as `/usr/local/bin`, is no longer replaced on ordinary runs; they say that a new version is available. For a scheduled run that should keep replacing it, add `--self-update`.
- `--only python` upgrades the virtual environment that is active, after a warning that names it. Runs without `--only` still skip it.
- `--dry-run` opens and ends by saying that nothing is changed, and marks modules `would run`. It used to end with `Done` and a 🎉, like a real run.
- The retry hint leaves out a module that failed only because `--require` or `REQUIRE_MODULES` needs it and it was skipped.
- Native Windows runs start faster when some tools are not installed. `updates` checks `PATH` before asking PowerShell for a tool, because PowerShell searches every installed module for a name it cannot find.
- `--json` runs use less CPU, because `date` starts at most once a second and not once for every event.

### Fixed

- `--mas-upgrade`, `--macos-updates`, and `--full` run `mas` and `macos` even when `SKIP_MODULES` in `~/.updatesrc` lists them. The sample config in the README listed both, so anyone who copied it got no App Store updates from these flags, and no explanation.
- `python` leaves packages installed with `pip install -e` alone. Upgrading one, or another package that needs a newer version of it, replaced your checkout with the published release. This needs pip 10 or later.
- `--non-interactive` no longer lets `skills` install updates with critical security findings. It passed `--yes`, which approves them; such an update now fails the module. The same applies to every run on native Windows, where the question would stay hidden.
- `node` always looks at npm's own packages. When npm-check-updates was installed with Bun or pnpm, it listed that manager's packages, so `updates` installed them into npm and missed npm's own updates.
- On macOS and Linux, a run that is killed outright, for example with `kill -9`, no longer leaves its helper processes behind. One kept printing `still running` messages and another kept reading a log file, both forever.

## [2.5.0] - 2026-12-23

### Changed

- `brew cleanup` no longer runs after every upgrade. Homebrew already cleans up each formula it upgrades, and everything every 30 days. Use `--brew-cleanup`, or put `BREW_CLEANUP=1` in `~/.updatesrc`, to run it each time, for example if you set `HOMEBREW_NO_INSTALL_CLEANUP`.

### Fixed

- On macOS, `updates` could sit idle for 30 seconds, or forever, after a command that finished almost instantly, because the process behind the `still running` messages missed the signal to stop. It is now told through a pipe, where the request cannot be missed.

## [2.4.0] - 2026-12-23

### Added

- `--check` lists available updates without installing anything. It exits `0` when everything is current, `3` when there are updates, and `1` when a check failed, and says "can't tell" for tools that cannot check. With `--json` it emits `outdated`, `check_result`, and `check_summary` events.
- Runs end with a `Changed` list of every package whose version changed. `--json` emits an `upgrade` event for each one, on macOS and Linux too.
- `gh` module: upgrades GitHub CLI extensions.
- `codex`, `opencode`, and `cursor` modules: update those CLIs with their own updaters. A copy that npm, Bun, Homebrew, winget, or another package manager installed is skipped, because that manager updates it.
- `go` now finds binaries you installed with `go install` and updates the ones with a newer release. `GO_BINARIES` still works and replaces detection when set.
- `REPOS_PATTERNS` in `~/.updatesrc` chooses which repos under `REPOS_DIR` the `repos` module pulls, such as `dotfiles,work/*`. Their `scripts/update.sh` runs only with `REPOS_RUN_SCRIPTS=1`; the default `aman-*-setup` repos keep running theirs, and `REPOS_RUN_SCRIPTS=0` turns that off.
- `--require <list>` and `REQUIRE_MODULES` fail a run when one of those modules is skipped, for example because a scheduled job cannot find the tool.
- Only one run changes things at a time. A second one stops with an error (exit `1`) instead of running the same tools twice. `--check`, `--dry-run`, and `--doctor` are not affected.

### Changed

- Native Windows: `WARN:` and `ERROR:` lines go to stderr, as SPEC says and as on macOS and Linux. They used to go to stdout.
- `node` skips with an explanation when Volta manages Node, because npm-check-updates refuses to run then. It used to fail every run.
- `upgrade` events are emitted after a module finishes and only for versions that really changed. Native Windows used to emit them before upgrading, whether or not the upgrade worked.

### Fixed

- `node` works again when an uninstalled Volta left `VOLTA_HOME` or a `PATH` entry behind.
- Native Windows: Ctrl+C while a batch file such as `npm.cmd` runs no longer leaves a hidden "Terminate batch job (Y/N)?" question behind that took the next line typed in the terminal.
- Native Windows: a damaged program on `PATH` no longer stops a run at a dialog until someone clicks it.
- Native Windows: `updates` typed in PowerShell runs in its own process, so Ctrl+C ends the run instead of closing the session. Self-update does not replace `updates.ps1`, so existing installs get this by re-running `install-windows.ps1`.

## [2.3.2] - 2026-12-23

### Fixed

- On macOS and Linux, Ctrl+C now stops a tool's own worker processes, not just the tool. Bash starts background commands with Ctrl+C ignored, and everything they start inherits that, so work such as a Homebrew download could carry on after `updates` returned the prompt. A tool now gets up to five seconds to clean up instead of a tenth of a second. SIGTERM, for example from `timeout` or a scheduler, reaches those workers too.
- On Linux, about 1 run in 25 kept a pipeline such as `updates | tee log` open for up to 30 seconds after finishing, because the timer behind the `still running` messages was left holding it.

## [2.3.1] - 2026-12-23

### Added

- `CLAUDE_CHANNEL=latest` or `stable` in `~/.updatesrc` makes the `claude` module install that release channel.
- `SKILLS_PROJECT=1` and `SKILLS_NPX=1` in `~/.updatesrc` turn on project-scope skill updates and running the skills CLI through `npx`.
- A run without `--only` in which every module was skipped now ends with a warning to check `PATH`. The exit code is still `0`.

### Changed

- `claude` runs `claude update` instead of `claude install latest`, so it follows the release channel chosen in Claude Code and updates package-manager installs through their package manager. For the v2.2.1 behavior, set `CLAUDE_CHANNEL=latest`.
- `skills` updates only global skills, and only through an installed `skills` command. It no longer edits the project in the current directory or downloads the CLI through `npx` unless you turn those on (see Added).
- `python` skips when a virtual environment is active, instead of upgrading every package in that project's environment. Deactivate it to upgrade global packages.

### Fixed

- `--log-file` no longer accepts an option as its path. `updates --log-file --dry-run` used to log to a file named `--dry-run` and run real updates; it is now a usage error (exit `2`). Use `./--name` for a file that really starts with `--`.
- `uv` and `mise` no longer fail when a package manager installed the tool and it refuses to update itself, and any other self-update failure no longer stops the tools it manages from being upgraded.
- `mas` under `--non-interactive` fails with an explanation instead of asking for a password when App Store updates are waiting.
- `zypper` works under `--non-interactive`: the option used to be placed where zypper rejects it, so every such run failed. Runs that finish but ask for a restart, or that skip a repository, now succeed with a warning.
- Self-update of a system-wide install tests the new copy before it replaces the old one, and needs `sudo` only once. It also no longer replaces a newer version that another run installed in the meantime, works when started as `bash updates`, and stops the run and cleans up on Ctrl+C.
- `--json` escapes every control character, so a color code in a message no longer makes the line invalid JSON.
- A background process started by a tool no longer keeps a pipeline such as `updates | tee log` open after `updates` exits, or `updates` itself waiting when `--log-file` is used on macOS.
- New `pip check` problems are no longer reported as pre-existing when the check before the upgrade failed without listing any.
- `--parallel` and `PARALLEL` accept `1` to `999`. A number too large for the shell used to make the `python` module wait forever.
- An exported `CDPATH` no longer sends a relative `REPOS_DIR` to another directory.
- Native Windows: `--only`, `--skip`, and `SKIP_MODULES` match module names in any case. `--skip WINGET` used to be accepted and then ignored.
- Native Windows: `winget` exit codes for "nothing to upgrade" and "restart to finish" no longer count as failures, and other failures show the code.
- Native Windows: a tool that cannot start fails only its own module instead of ending the whole run.
- Native Windows: `go` and `python` keep going after one package fails, as on macOS and Linux.
- Native Windows: reinstalling or self-updating to the same version repairs a damaged payload instead of keeping it, and self-update starts the new version once before switching to it, so a broken one never becomes active.
- On macOS and Linux, an argument after `--` is now a usage error (exit `2`), as the CLI contract already required, instead of being silently ignored: `updates -- --dry-run` used to run real updates. A trailing `--` is still accepted.
- The native Windows bootstrap (`updates.ps1`) no longer lets PowerShell consume `--` or claim arguments such as `-o` and `-Verbose`, so `updates -- --dry-run` is a usage error rather than a dry run, `updates --dry-run --` works, and `-o` is reported as an unknown option. Self-update does not replace `updates.ps1` or `updates.cmd`, so existing installs get this fix by re-running `install-windows.ps1`.
- After a native Windows self-update, the restarted run's output is shown and its exit code is returned. Previously its standard output was swallowed and the command then failed with `payload launch failed`. The restart also no longer goes through `cmd.exe`, so arguments containing `&`, `%`, `^`, quotes, or a trailing backslash reach it unchanged. The self-update *to* this release is still restarted by the old code, so that one run can end with `payload launch failed` even though the update was applied.
- On macOS and Linux, the 30-second `still running` messages pause while a command is reading keys from the terminal, such as Homebrew's `[y/n]` upgrade confirmation or a password prompt. They used to keep printing, pushing the prompt off screen, and under Homebrew's single-key prompt each message started where the previous one ended. They also stay off while sudo 1.9.14 or later runs a command through its own terminal, because sudo keeps your terminal in the same raw mode. A run in the background (`updates >log &`) keeps printing them. With a terminal, the message every five minutes also says the command may be waiting for input, because a command can wait on a prompt it hides by capturing its own output.
- When a `repos` post-pull script (`./scripts/update.sh`) fails, the error and closing recap now include its exit status and last output line, such as `update.sh exited 1: === 3 verification issue(s) found ===`, instead of only `post-pull action failed: <path>`. The script's output now streams to stderr.

## [2.3.0] - 2026-11-11

### Added

- At `info`/`debug`, Bash runs end with a `Results` recap: one line per module with a status marker, its duration, and the reason for any skip or failure, followed by any warnings that scrolled past and, when something failed, a `--only` retry hint. The stable `==> ... END` and `==> SUMMARY` lines are unchanged.
- At `info`/`debug`, native Windows runs end with a `Results` recap, warnings list, and `--only` retry hint like Bash (without colors, failed-command notes, or `~/` paths).

### Changed

- Repeated `--only` flags no longer accumulate: the last one wins and replaces any earlier list, so adding the retry hint's `--only <csv>` reruns just those modules. An empty `--only` list is now a usage error (exit `2`) instead of selecting every module; so are an empty `--skip` list and an empty `--log-file` path. If you passed `--only` more than once, combine the lists (`--only brew,node`); in wrappers, pass `--only`, `--skip`, or `--log-file` only when the value is non-empty (for example `${SKIP:+--skip} ${SKIP:+"$SKIP"}`, which works in bash, sh, and zsh).
- A skipped module's lone warning appears once, on its recap line, instead of also under `Warnings`. `shell` and `repos` skips where every Git repo is ineligible now say `no eligible Git repos` (`Git repo not eligible` for a single repo) and keep each repo's warning under `Warnings`.
- Bash `--help` groups options into Run, Inspect, Output, Configuration, and Module options sections.
- On a color TTY, Bash shows state-changing commands in bold and internal checks dimmed.
- Bash Git preflight for `shell` and `repos` uses one `git status --porcelain=v2 --branch` call per repo instead of four, so each repo shows one progress line.
- Bash runs reuse the Python interpreter resolved during the self-update check instead of probing again in later modules.

### Fixed

- The native Windows payload keeps empty arguments it receives (for example through `pwsh -File`), so `--only "" bun` is a usage error instead of running `bun`, and a stray `""` is rejected like on Bash. PowerShell's `&` call operator still drops `""` before `updates.cmd` sees it.
- Bash `--json` no longer writes ANSI colors into a redirected stderr when stdout is a terminal.
- Bash `--log-file` accepts paths that start with `-`.
- `bun` module no longer fails on Bash or native Windows when no Bun global packages are installed (`bun update -g` reports "No package.json, so nothing to update").

## [2.2.1] - 2026-10-03

### Changed

- Update Claude Code from the latest release channel with `claude install latest` on Bash and native Windows.

## [2.2.0] - 2026-09-07

### Added

- `skills` module on Bash and native Windows: updates agent skills in both project and global scopes via `skills update --project --global` (matching the interactive "Both" option without prompting), falling back to `npx --yes skills update` when the `skills` CLI is not installed; `--non-interactive` appends `--yes` to skip upstream-deletion prompts.

### Changed

- Show Unix command phases and elapsed progress every 30 seconds at info/debug log levels, preserving JSONL stdout and allowing long installations to continue until cancelled.
- Stream Unix npm installation stderr and guarded pip installation output; report parallel pip workers as they finish while retaining separate package logs.

### Fixed

- Run native Windows skill updates from the caller's project directory instead of the `updates` installation directory, for both direct and `npx` execution.
- Make Unix command and capture waits interruptible, preserve interactive stdin and exit statuses, and clean owned children, output helpers, and temporary resources on SIGINT/SIGTERM.
- Disable prompts for background pip installations and for discovery/planning under `--non-interactive`.
- Honor `--non-interactive` for Homebrew upgrade-table confirmation with command-scoped `HOMEBREW_NO_ASK=1`; explain the confirmation prompt during interactive runs.

## [2.1.3] - 2026-08-10

### Fixed

- Prefer fnm-managed Node tools before the existing NVM fallback on macOS and Linux, preventing stale NVM installations from overriding an active fnm setup.
- Update both pi itself and its installed extensions with `pi update --all` on Bash and native Windows.

## [2.1.2] - 2026-07-25

### Fixed

- Verify every npm-check-updates candidate with npm's engine-strict dry-run before installation, warning and skipping candidates that are incompatible with the active Node runtime even when npm-check-updates returns them.

## [2.1.1] - 2026-07-25

### Changed

- Filter global npm upgrade plans with npm-check-updates `--enginesNode`, fall back only to capable adapters, and install compatible candidates independently so one package failure does not block later packages.
- Preflight Git-backed `shell` and `repos` updates for branch, upstream, tracked worktree, and divergence state; skip ineligible repositories and use fast-forward-only pulls for eligible repositories.

### Fixed

- Treat `EBADENGINE` diagnostics as active-runtime incompatibilities even when npm exits successfully, while preserving bounded peer/install-script retries and final package diagnostics.
- Fail development-repository pulls and post-pull actions without stopping remaining repository processing; aggregate mixed successful/skipped results consistently.

## [2.1.0] - 2026-07-12

### Added

- Local-only, read-only `--doctor` diagnostics on Bash and native Windows, with stable human output, `doctor_check`/`doctor_summary` JSONL events, and integrity-sensitive exit codes.
- Native Windows support for the default-on `claude` and `pi` modules.
- Optional `-SourceZipSha256` verification for local Windows installer ZIPs; unhashed local ZIPs remain accepted in v2.1 with a trust warning.
- Shared release invariant validation and isolated release guard tests covering unsafe paths, dirty trees, version mismatches, existing tags, verification failure, and annotated tags.
- `NODE_NPM_INSTALL_FLAGS` config key in `~/.updatesrc` to pass extra whitespace-separated flags (for example `--legacy-peer-deps`) to the node module's `npm install -g` invocation, scoped to `updates` instead of requiring a global `~/.npmrc` override. Supported on both Bash and native Windows PowerShell.

### Changed

- Windows install/self-update stages and validates complete payloads before atomically committing bootstrap metadata and activating the new current pointer.
- Native Windows module selection and invocation use one handler-owning registry.

### Fixed

- Treat self-update cache metadata as untrusted scheduling hints, so cached tags cannot bypass live release trust and artifact verification before applying an update.
- Guard Bash Python upgrades in PEP 668 externally-managed environments by dry-running wheel-only user-site plans, pruning unsafe packages, re-checking the safe subset in one combined dry-run, installing only that set, and running `pip check`. The guard treats system-only packages as new user-site installs, requires pip `--dry-run --report` support before entering the guarded path, prefers public `packaging` APIs, falls back to pip's vendored copy only when needed, routes guarded pip output away from JSON stdout, warns instead of failing for remaining pre-existing `pip check` issues, and only passes `--break-system-packages` when pip supports it.

## [2.0.2] - 2026-06-19

### Fixed

- Source NVM before resolving npm tooling for global Node updates, so NVM-managed npm/ncu binaries are preferred in non-interactive runs.
- Suppress the expected first-pass npm `ERESOLVE` details when the `--legacy-peer-deps` retry succeeds.
- Retry once with npm's suggested one-shot `--allow-scripts=...` list when npm reports skipped global install scripts.

## [2.0.1] - 2026-06-17

### Fixed

- Retry global npm upgrades with `--legacy-peer-deps` only when npm fails with `ERESOLVE`, allowing packages with upstream optional peer metadata conflicts to update while keeping normal npm failures strict.

## [2.0.0] - 2026-06-08

### Added

- Native Windows support via `updates.cmd` and `updates.ps1` with PowerShell 7 (`pwsh`) as the only supported Windows runtime.
- Native Windows installer/bootstrap script for the official `%LOCALAPPDATA%\\Programs\\updates` standalone layout.
- New Windows-facing release artifacts: `updates-windows.zip`, `updates-release.json`, and `install-source.json`.
- CI now builds and verifies release dist artifacts on normal push/PR runs.
- Windows modules: `winget` and `bun`.
- Native Windows support for `node`, `python`, `uv`, `pipx`, `rustup`, and `go`.

### Changed

- `updates` self-update is now GitHub Releases only for the canonical repo `amanthanvi/updates`.
- Self-update trust now requires release asset digests, `SHA256SUMS`, `updates-release.json`, and immutable published releases.
- Native Windows self-update is limited to official standalone installs rooted at `%LOCALAPPDATA%\\Programs\\updates`.
- Config parsing/documentation now treats `~/.updatesrc` as a BOM-tolerant line-oriented `KEY=value` file instead of a shell-sourced file.

### Removed

- `UPDATES_SELF_UPDATE_REPO`; custom self-update repos are no longer supported.
- Any documented expectation that `updates` itself ships through third-party package-manager channels.

## [1.3.0] - 2026-04-14

### Added

- `pi` module: updates installed extensions of the `pi` AI coding CLI via `pi update`.

## [1.2.0] - 2026-03-22

### Added

- `repos` module: auto-discovers and updates `aman-*-setup` git repos under `~/GitRepos`, with optional `./scripts/update.sh` post-pull execution.
- `REPOS_DIR` config key in `~/.updatesrc` to override the default repos base directory.

## [1.1.0] - 2026-03-21

### Added

- 15 new test cases: `--strict`, `--log-file`, `--parallel` validation, Linux dnf/pacman/zypper/apk modules, config quoted values, config boolean keys, pipx/rustup/claude module assertions, empty ncu output handling. Test count: 33 → 48.
- 11 navigable section markers (`grep '^# SECTION:' updates`) for codebase orientation.
- `config_set_bool()` helper to DRY 7 identical boolean config patterns.

### Fixed

- Python parallel pip upgrades no longer interleave output across packages. Each process writes to a temp file and output is replayed sequentially.
- Self-update re-exec now uses original CLI args captured at script entry instead of `main()`'s `$@`, ensuring consistent behavior when config changes between versions.

### Changed

- Bug report template now supports Linux (renamed "macOS version" → "Operating system").

## [1.0.2] - 2026-03-21

### Fixed

- Use fd 3 for MODULE_REGISTRY reads to preserve stdin for interactive commands.

## [1.0.1] - 2026-03-09

### Changed

- Centralized module metadata into a single registry so module validation, listing, platform support, and dispatch stay in sync.
- Normal self-update checks now use a best-effort per-repo cache for GitHub release metadata and `--self-update` forces a live refresh.
- On macOS, the default Homebrew formula-only reminder is now info-level; cask/App Management advisories remain warnings.

### Fixed

- JSON mode now keeps stdout pure while reusing cached timestamps and internal stdout-only helpers.
- Self-update now skips git checkouts and symlink installs before network checks and falls back to cached release metadata when the live GitHub tag lookup fails.

## [1.0.0] - 2026-02-07

### Removed

- Removed deprecated flags introduced in `0.9.0`: `-q`/`--quiet`, `-v`/`--verbose`, `--python-break-system-packages`, `--[no-]brew-casks`, `--[no-]brew-greedy`.

## [0.9.0] - 2026-02-07

### Added

- `--log-level <error|warn|info|debug>` (replaces `--quiet`/`--verbose`).
- `--json` mode: JSONL events on stdout; human output on stderr.
- `~/.updatesrc` config file support + `--no-config`.
- `--brew-mode <formula|casks|greedy>` (replaces `--brew-casks`/`--brew-greedy`).
- `--pip-force` (replaces `--python-break-system-packages`).
- `-n` alias for `--non-interactive`.
- New modules: `uv`, `mise`, `go` (`go` reads `GO_BINARIES` from `~/.updatesrc`, defaulting to `@latest`).
- CI runs lint/tests on macOS and Linux.

### Deprecated

- `-q` / `--quiet` (use `--log-level warn`).
- `-v` / `--verbose` (use `--log-level debug`).
- `--python-break-system-packages` (use `--pip-force`).
- `--brew-casks`, `--brew-greedy` (use `--brew-mode`).

## [0.8.1] - 2026-01-30

### Fixed

- Self-update now accepts checksum entries that include a path prefix (e.g. `dist/updates`).
- Release `SHA256SUMS` now uses basenames (enables self-update from `v0.8.0`).

## [0.8.0] - 2026-01-30

### Added

- Self-update support: checks GitHub Releases and updates the installed `updates` script.

## [0.7.0] - 2026-01-17

### Added

- `shell` module to update Oh My Zsh and custom git plugins/themes.

## [0.6.0] - 2026-01-04

### Added

- `--full` preset to enable app/system update modules (Homebrew casks, `mas`, `macos`).
- `--brew-casks` / `--no-brew-casks` flags.
- `--mas-upgrade` / `--no-mas-upgrade` flags.
- `--macos-updates` / `--no-macos-updates` flags.

### Changed

- On macOS, Homebrew cask upgrades are disabled by default (formula upgrades still run).
- On macOS, the `mas` and `macos` modules are disabled by default.

## [0.5.1] - 2026-01-02

### Added

- TTY-only ANSI colors for boundary lines and `WARN:`/`ERROR:` prefixes (disable with `--no-color` or `NO_COLOR=1`).

## [0.5.0] - 2026-01-02

### Added

- Standardized per-module boundary lines (`==> <module> START/END`) and a summary line.
- SIGINT/SIGTERM handling with explicit exit codes.

### Changed

- Linux `apt-get` non-interactive upgrades set `DEBIAN_FRONTEND=noninteractive`.
- Python `pip` calls disable the version check to reduce overhead/noise.
- `--only` now validates that selected modules are supported on the current platform.

## [0.4.0] - 2026-01-02

### Added

- `SPEC.md` as a centralized, living specification for the CLI/module contract.
- `PLAN.md` as the execution checklist for this release.
- Linux support (including WSL detection).
- `linux` module to upgrade system packages via an auto-detected package manager.
- `--python-break-system-packages` flag to opt into unsafe PEP 668 overrides.

### Changed

- `updates` now supports macOS and Linux (no longer macOS-only).
- Python upgrades default to user-site packages when PEP 668 externally-managed is detected.

## [0.3.0] - 2025-12-30

### Added

- Modular CLI with `--only/--skip`, `--dry-run`, `--log-file`, and `--strict`.
- Modules: `mas`, `pipx`, `rustup` (in addition to existing brew/npm/pip/claude/macos checks).
- Lint + tests + CI workflow.
