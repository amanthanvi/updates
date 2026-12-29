# Feature: an ending that says what happened

- [x] Recap: versions changed per module, missing tools on one line, `not run` after `--strict` and Ctrl+C, and `macos` as a list only.
- [x] Every failed module prints an `ERROR:` line and emits an `error` event, with the tool's own reason where its stderr is kept. Long or interactive tools keep the terminal, so their reason stays in their own output.
- [x] `--log-level warn` keeps failed modules and the retry hint.
- [x] Native Windows parity, except the recap after Ctrl+C, which ends `updates` at once there.
- [x] Checked on a real pseudo-terminal: colors, a failure, and Ctrl+C during a module.

---

# Fix: a stop line lost to the timer

- [x] When the `still running` helper's timer fires just as the line that stops it arrives, Bash can take the line and still report a timeout. The helper now also ends when its command is gone, and still sees commands that `sudo` runs as root.
- [x] Tests: a run whose stop line is always lost still ends; messages continue for a command that `kill -0` may not reach, and after an earlier helper left its stop line unread. Each line names its command, so a leftover one is ignored.

---

# Release preparation: v2.6.0

- [x] Include the safer defaults from #40, the flag and dry-run fixes from #45, the faster runs from #41 and #42, the helper process fix from #47, and the release gate from #37.
- [x] Align Unix/Windows versions, installer defaults, self-update test fixtures, README, SPEC, and the dated changelog for v2.6.0.
- Release gates: `./scripts/release.sh 2.6.0`, green cross-platform CI on `main` for the release commit, and the existing GitHub release workflow's artifact and attestation verification.

---

# Fix: helpers that outlive a killed run

- [x] The `still running` helper and the one that copies a tool's output end when the run they belong to is gone, for example after `kill -9`.
- [x] Tests: each helper is gone soon after its run is killed, while the tool it was following still runs.

---

# Fix: flags that beat config, and dry runs that say so

- [x] `--mas-upgrade`, `--macos-updates`, and `--full` run `mas` and `macos` even when `SKIP_MODULES` lists them; the README sample no longer lists them.
- [x] `--dry-run` opens and ends by saying that nothing is changed, and marks modules `would run`, on Bash and native Windows.

---

# Fix: change only what was asked for

- [x] Self-update uses `sudo` only with an explicit `--self-update`, and announces the password prompt; other runs name the new version and how to install it.
- [x] `python`: `--only python` upgrades an active virtual environment after naming it; other runs still skip it. Editable installs are never upgraded, also not as a dependency of another package.
- [x] `skills` gets no input instead of `--yes` under `-n`, and always on native Windows.
- [x] `node` passes `--packageManager npm`, so an npm-check-updates from Bun or pnpm plans npm's packages.
- [x] The retry hint leaves out required modules that were skipped.
- [x] Checked against real tools: `pip list --exclude-editable` and a constraints file with an editable install, and npm-check-updates 23.1.1 installed under Bun.

---

# Release preparation: v2.5.0

- [x] Include the progress helper fix from #34 and the opt-in `brew cleanup` from #35.
- [x] Align Unix/Windows versions, installer defaults, self-update test fixtures, README, SPEC, and the dated changelog for v2.5.0.
- Release gates: `./scripts/release.sh 2.5.0`, green cross-platform CI, and the existing GitHub release workflow's artifact and attestation verification.

---

# Change: test cases run side by side

- [x] Run each Unix case in a process of its own, with its own temp folder, `HOME`, cache, and lock (`tests/run_cases.py`); Windows cases go to a pool of workers with the same separation.
- [x] Remove avoidable costs: two programs started for each file in `/usr/bin`, and a search of every installed PowerShell module for each missing tool.
- [x] Fail a run when a case fails, crashes, stops early, hangs, or does not run, and state how many cases ran and how many are registered.
- [x] Compare case names with the previous runner: the same 164 on Unix and 90 on Windows.
- [x] Keep results independent of how busy the machine is: a wait for a stub to start only ends a hang, and limits on what `updates` does afterwards are unchanged.
- [x] `scripts/test.sh` on Windows: start Git Bash rather than WSL's Bash, and run the Windows cases whatever the Unix ones did.
- One case still waits for the default 30-second progress interval, so a Unix run cannot take less than about 31 seconds.

---

# Change: `brew cleanup` is opt-in

- [x] Turn `BREW_CLEANUP` off by default, also with `--full`; `--brew-cleanup` and `BREW_CLEANUP=1` still run it.
- [x] Tests: no cleanup by default in formula and greedy mode; config and flag turn it on, and `--no-brew-cleanup` overrides config.

---

# Performance: reuse Git's post-fetch behind count

- [x] Reuse the validated status count for `--check` on Bash and keep both preflight inspections.
- [x] Cover padded zero, an available update, and the command count in the local Git check fixture.

---

# Fix: progress helper that misses its stop signal

- [x] Stop the `still running` helper by writing to a private pipe it waits on, instead of with a signal it can lose while starting. The wait is also its timer, so it no longer starts a `sleep` process for every command.
- [x] Tests: 50 runs whose commands end instantly, half of them started with SIGINT ignored, each exit and close their output at once; the helper starts no timer process and is gone when the run ends.

---

# Release preparation: v2.4.0

- [x] Include `--check`, the `Changed` list, the new modules, and the changes for scheduled runs from #31.
- [x] Align Unix/Windows versions, installer defaults, self-update test fixtures, README, SPEC, and the dated changelog for v2.4.0.
- Release gates: `./scripts/release.sh 2.4.0`, green cross-platform CI, and the existing GitHub release workflow's artifact and attestation verification.

---

# Feature: v2.4.0 check, changes, new modules, and scheduled runs

- [x] `--check` on Bash and native Windows, with exit `3`, a "can't tell" state, and JSONL events.
- [x] `Changed` recap and `upgrade` events from comparing installed versions before and after each module.
- [x] Modules `gh`, `codex`, `opencode`, and `cursor`; Go binary detection; `REPOS_PATTERNS` and `REPOS_RUN_SCRIPTS`.
- [x] One run at a time, `--require` and `REQUIRE_MODULES`, and scheduling recipes in the README.
- [x] Checked against real tools: `--check` on macOS, and check, upgrade, check again in Debian, Alpine, Fedora, and openSUSE containers (`--check` only on Arch).
- [x] Findings from review and a real Windows machine: wide names in winget tables, a lock left by runs inside PowerShell, batch files and dialogs that outlive Ctrl+C, leftover-lock races, and `--check` agreeing with what a run would do.

---

# Release preparation: v2.3.2

- [x] Include the cancellation and pipeline fixes from #32.
- [x] Align Unix/Windows versions, installer defaults, self-update test fixtures, README, SPEC, and the dated changelog for v2.3.2.
- Release gates: `./scripts/release.sh 2.3.2`, green cross-platform CI, and the existing GitHub release workflow's artifact and attestation verification.

---

# Fix: Ctrl+C stops a tool's own workers

- [x] Start commands with SIGINT at its default (`/bin/zsh` resets it where Bash 3.2 cannot).
- [x] On cancellation, stop the tool's whole process tree: up to 5 seconds of its own cleanup after Ctrl+C, then SIGTERM, then SIGKILL.
- [x] Tests: a real pseudo-terminal Ctrl+C with a nested worker, a tool that needs time to clean up, and SIGTERM with a worker that ignores it.

---

# Release preparation: v2.3.1

- [x] Include the `--log-file`, module, self-update, and native Windows fixes from #26 to #30.
- [x] Align Unix/Windows versions, installer defaults, self-update test fixtures, README, SPEC, and the dated changelog for v2.3.1.
- Release gates: `./scripts/release.sh 2.3.1`, green cross-platform CI, and the existing GitHub release workflow's artifact and attestation verification.

---

# Fix: v2.3.1 safety and module fixes

- [x] `--log-file` refuses an option as its path on Bash and native Windows.
- [x] Modules: `python` skips virtual environments; `uv`/`mise` tolerate package-managed installs; `claude` follows the user's channel; `skills` defaults to global scope without `npx`; `mas` never prompts under `-n`; `zypper` and `winget` exit codes.
- [x] Unix self-update tests the staged copy before replacing a system-wide install, keeps a newer copy from another run, and cleans up its download on interrupt.
- [x] JSONL control characters, inherited descriptors, `CDPATH`, `PARALLEL` range, and the empty `pip check` baseline.
- [x] Native Windows: module names in any case, modules that cannot start, payload repair on reinstall, and rollback when the restart cannot start.
- [x] ShellCheck 0.12 passes; `bash -n` checks every script; tests no longer hard-code release versions for Unix self-update.
- [x] Remove two private maintenance notes from `docs/`.

---

# Fix: say why a repos post-pull script failed

- [x] Run `./scripts/update.sh` through `command_logged`, so its output streams live and is also kept for the failure message.
- [x] On failure, add `exited N: <last non-blank output line>` to the error, the closing recap, and the JSONL `error` event.
- [x] Strip color, charset, and hyperlink escape sequences and any other control characters, so the JSONL event stays valid; cap the line at 200 characters.
- [x] Tests: the recap and error line carry the exit status and last line; `--json` output stays parseable when the last line holds terminal controls.
- [x] Follow-up review: drop NUL bytes before `sed` (BSD sed aborts on them), strip private-mode CSI sequences such as `ESC[?25l`, cap at 200 bytes in every locale without splitting a UTF-8 character, and document that post-pull output streams to stderr.

---

# Fix: progress messages over terminal prompts

- [x] Skip a Unix `still running` message while the terminal on stdin, or else the controlling terminal, has echo or line editing off (a command is reading keys, such as Homebrew's `[y/n]` confirmation or a password; sudo's own pseudo-terminal keeps it raw too).
- [x] Pause only while `updates` is the terminal's foreground job, so a background run (whose terminal mode comes from the shell's prompt) keeps printing.
- [x] Every five minutes (every tenth interval, or the next printed message if that one is skipped), messages on a terminal say the command may be waiting for input, for prompts a command hides by capturing its own output.
- [x] Tests: stubbed `stty` modes (raw, no echo, single key, cooked with lookalike flags, no terminal) that answer only on updates' stdin and pace the stub by checks, not sleeps; foreground, background, no-terminal (Linux `-1`, macOS `0`), failed, empty, and malformed `ps` results; a hint carried past a skipped message; a real pseudo-terminal with a raw-mode prompt (terminal on stdin, and only the controlling terminal) and a background job behind a no-echo shell prompt.

---

# Change: read captured output directly in Bash

- [x] Read command stdout and saved stderr from temporary files without starting `cat` for each read.

---

# Fix: arguments after `--` and the Windows self-update relaunch

- [x] Bash rejects any argument after `--` (exit `2`) instead of ignoring it.
- [x] Windows bootstrap uses `$args` so PowerShell's binder cannot consume `--` or claim `-o`/`-Verbose` (existing installs get it by re-running the installer; self-update does not replace the bootstrap).
- [x] Windows self-update relaunch starts the installed `updates.ps1` in `pwsh` with `ProcessStartInfo.ArgumentList`, inherited streams, and the current directory, so output is no longer captured and `cmd.exe` cannot reinterpret arguments.
- [x] Tests: Bash `--` cases; Windows bootstrap `--`/`-o` cases; real relaunch with `&`, `%`, quotes, trailing backslashes, and an empty argument.

---

# Release preparation: v2.3.0

- [x] Include the closing recap and retry hint on Bash and native Windows, the Bun empty-globals fix, last-`--only`-wins, and empty-value usage errors already on main.
- [x] Align Unix/Windows versions, installer defaults, self-update test fixtures, README, SPEC, and the dated changelog for v2.3.0.
- Release gates: `./scripts/release.sh 2.3.0`, green cross-platform CI, and the existing GitHub release workflow's artifact and attestation verification.

---

# Plan: polished run output

## Goal

- Make a full run on Bash and native Windows easy to read at a glance, in the style of `npx skills`, without changing the frozen v2 boundary/summary lines or the JSONL contract.

## Execution checklist

- [x] End each run with a `Results` recap: status marker, duration, and a skip/failure reason per module, plus resurfaced warnings.
- [x] Finish failed runs with a plain `--only <failures>` retry hint.
- [x] Color human output by its own stream (stdout, or stderr under `--json`); bold state-changing commands and dim internal checks on a TTY.
- [x] Group `--help` options into Run, Inspect, Output, Configuration, and Module options.
- [x] Pass lint and Bash tests; recap and color behavior covered by tests and pty checks.
- [x] Native Windows recap parity: same `Results`/`Warnings` blocks, retry hint, and `--strict` note.
- [x] Treat empty Bun globals as up to date on native Windows too.
- [x] Show a skipped module's lone warning once: on its recap line, not again under `Warnings`; multi-repo Git skips get their own reason.
- [x] Make the last `--only` win so the retry hint narrows commands that already use `--only`; reject empty `--only` lists.
- [x] Pass lint and Bash tests; stubbed PowerShell smoke on macOS; native Windows tests run in CI.

---

# Performance: skip inventories for missing commands

- [x] Skip Bash version inventories for missing tools before creating query files. Clear stale command stderr on this path and retain specialized detection for Linux, Python and Node.
- [x] Extend the missing dependency test to cover skipped temporary work and stale stderr.

---

# Plan: skills module structure cleanup

## Goal

- Simplify the landed `skills` module implementation without changing its public command contract.

## Execution checklist

- [x] Fold Bash `skills_update_argv` + global `SKILLS_UPDATE_ARGV` into `module_skills` with a local argv array.
- [x] Keep Windows `Invoke-LoggedProcess` default at InstallRoot; skills alone passes caller cwd (avoids pip cwd hijack and non-filesystem PS locations).
- [x] Deslop skills comments / List boilerplate and trim the PATH-isolation test note.
- [x] Pass lint and Bash tests; native Windows harness remains host-dependent.

---

# Release preparation: v2.2.1

- [x] Include the Claude latest-channel retarget and the skills argv/cwd cleanup already on main.
- [x] Align Unix/Windows versions, installer defaults, self-update test fixtures, README, SPEC, and the dated changelog for v2.2.1.
- Release gates: `./scripts/release.sh 2.2.1`, green cross-platform CI, and the existing GitHub release workflow's artifact and attestation verification.

---

# Release preparation: v2.2.0

- [x] Include merged project/global skill support, the Windows project-directory fix, and Unix cancellation/progress improvements.
- [x] Align Unix/Windows versions, installer defaults, self-update test fixtures, README, SPEC, and the dated changelog for v2.2.0.
- Release gates: `./scripts/release.sh 2.2.0`, green cross-platform CI, and the existing GitHub release workflow's artifact and attestation verification.

---

# Plan: macOS stalls and visible update progress

## Goal

- Make Unix updates cancellable and expose the active phase without automatic installation timeouts or changes to public flags and JSONL events.

## Live diagnosis

- Reproduced the apparent stall after Homebrew 6.0.22's upgrade table: its default ask mode was waiting for confirmation, rather than a frozen command.
- The initial diagnostic run updated Homebrew itself, shell repositories, and one npm package. The first Ctrl+C failed the brew module but allowed later modules to run; the second stopped the run at npm preflight. The identified pause is covered by isolated Homebrew prompt regressions; no additional live upgrade is needed for validation.

## Execution checklist

- [x] Introduce Bash 3.2-compatible managed execution/capture helpers with interruptible waits, owned-child cleanup, preserved stdin, and accurate exit statuses.
- [x] Announce slow phases and emit elapsed human progress every 30 seconds at info/debug log levels, routing human output to stderr with JSON.
- [x] Stream npm stderr and guarded pip installation diagnostics; report parallel pip completion with separate package logs.
- [x] Disable background pip prompts and discovery/planning prompts under `-n`.
- [x] Scope `HOMEBREW_NO_ASK=1` to brew commands under `-n`; preserve interactive confirmation with a clear hint.
- [x] Document cancellation, progress, and diagnostics in README, SPEC, and CHANGELOG without a release/version bump.
- [x] Verify synchronized SIGINT/SIGTERM cleanup for commands, captures, npm preflights, and parallel pip workers, plus interactive stdin under a pseudo-terminal.
- [x] Verify live diagnostics, failure propagation, JSONL purity with logging, and existing npm/Python safety behavior.
- [x] Run lint and full tests on macOS Bash 3.2 and shared-runner coverage on Linux; use isolated homes and stub commands for installed-copy checks.
- [x] Reproduce the table pause in a real update run and identify Homebrew confirmation as the cause.
- [x] Validate Homebrew non-interactive environment scoping and interactive prompt behavior.

---

# Plan: skills module updates

## Goal

- Add a `skills` module that updates agent skills in both project and global scopes by default, matching `npx skills update`'s interactive "Both" option without prompting.

## Execution checklist

- [x] Register a default-on `skills` module between `pi` and `mise` on Bash and native Windows.
- [x] Resolve the backing command as the `skills` CLI first, then `npx --yes skills`; skip gracefully when neither exists and fail under `--only`.
- [x] Run `skills update --project --global`, appending `--yes` under `--non-interactive`; dry-run prints the resolved command without executing.
- [x] Cover direct, npx-fallback, non-interactive, dry-run, and missing-dependency behavior in Bash tests; mirror success, fallback, and missing-dependency coverage in native Windows tests.
- [x] Preserve the caller's project directory on native Windows and cover project paths containing spaces on both platforms.
- [x] Update README, SPEC (module matrix, execution order, §8.15), CHANGELOG, and this plan.
- [x] Pass lint and full local tests; record native Windows validation availability.

Validation: `./scripts/lint.sh`, `./scripts/test.sh`, and the focused skills tests under `/bin/bash` passed on macOS. An isolated PowerShell handler check reproduced the wrong working directory before the fix and passed for direct/npx adapters afterward. Native Windows execution remains unverified on this host; all skill update commands were stubbed.

---

# Plan: v2.1.3 fnm and complete pi updates

## Goal

- Keep global Node updates on the intended fnm runtime and make the pi module cover both the CLI and installed extensions.

## Execution checklist

- [x] Prefer fnm initialization from PATH, `$FNM_DIR`, or the standard Linux install path.
- [x] Preserve NVM as the fallback manager.
- [x] Run `pi update --all` on Bash and native Windows.
- [x] Add manager-precedence and exact-command regression coverage.
- [x] Pass lint and Bash tests; native-Windows tests unavailable on this Linux host.
- [x] Release `v2.1.3` from a clean, reviewed, green commit.

---

# Plan: v2.1.2 authoritative Node engine validation

## Goal

- Close the npm-check-updates `--enginesNode` acceptance gap without changing the public v2 CLI/JSONL contract or adding runtime dependencies.

## Execution checklist

- [x] Reproduce npm-check-updates returning `npm@12.0.1` under incompatible NVM Node `v24.13.0`.
- [x] Confirm npm's engine-strict dry-run rejects the same candidate.
- [x] Preflight each planned candidate before its mutating install on Bash and native Windows.
- [x] Warn and skip only on `EBADENGINE`; preserve the real-install path for inconclusive preflight failures.
- [x] Retain resolution flags, exclude engine overrides from preflight, and preserve all configured flags for the real install.
- [x] Cover warning/skip, later-package continuation, real-install `EBADENGINE`, configured flags, and JSONL purity.
- [x] Complete clean bot reviews and squash-merge the hotfix.
- [x] Release `v2.1.2` from a clean, reviewed, green commit.

---

# Plan: v2.1.1 Node and Git resilience

## Goal

- Prevent persistent runtime-incompatible npm upgrades and unsafe Git pulls without changing the public v2 CLI or JSONL contracts.

## Execution checklist

- [x] Require npm-check-updates `--enginesNode` support and fall back from incapable direct adapters to `npx`.
- [x] Skip by default or fail under `--only node` when no engine-aware updater exists.
- [x] Install npm globals per package and normalize peer, install-script, incompatible-engine, and fatal outcomes.
- [x] Preserve existing bounded peer/install-script retries; do not retry engine, network, auth, or permission failures.
- [x] Share Git preflight and result aggregation across `shell` and `repos`.
- [x] Warn and skip detached, missing-upstream, and dirty repos without mutating branch state.
- [x] Fail diverged histories, pull failures, and post-pull action failures while continuing other repos.
- [x] Add Bash real-repository coverage and native Windows Node parity fixtures.
- [x] Keep flags, config keys, exit codes, JSONL event types, summaries, and runtime dependencies unchanged.
- [x] Update README and SPEC contracts.
- [x] Release `v2.1.1` only from a clean, reviewed, green commit.

---

# Plan: v2.1.0

## Goal

Ship a safer, diagnosable `updates` release while preserving the v2 CLI contract and dependency-free distribution model.

## Execution checklist

### Safety characterization

- [x] Add selectable Bash test cases without changing the default full-suite invocation.
- [x] Synchronize SIGINT/SIGTERM tests and verify active-child termination with exit `130`/`143`.
- [x] Centralize release invariants and cover unsafe paths, dirty trees, existing tags, verification failure, and annotated-tag creation.
- [x] Add Windows failure injection at every install/self-update commit boundary.

### Windows install and self-update

- [x] Authenticate network release metadata and assets before extraction.
- [x] Add optional `-SourceZipSha256`; warn when a local ZIP is accepted without it.
- [x] Stage and validate complete version directories before atomically committing bootstrap, receipt, and pointers.
- [x] Keep the previously runnable payload active through every interrupted or failed upgrade state.

### Cross-platform doctor

- [x] Add local-only, read-only `--doctor` with stable human checks.
- [x] Add JSONL `doctor_check` and `doctor_summary` events with stdout purity.
- [x] Return `0` for healthy/warnings, `1` for failed checks, and `2` for usage/configuration errors.
- [x] Cover healthy, warning, failure, offline, JSONL, exit-code, and no-mutation behavior on Bash and Windows.

### Windows parity and simplification

- [x] Add default-on native Windows `claude` and `pi` modules.
- [x] Route all Windows module metadata, selection, and invocation through one registry.
- [x] Investigate `mise` ownership behavior; defer unless one safe command sequence covers supported installs.
- [x] Preserve the dependency-free Bash self-update parser fallback and independently distributed containment helpers.

### Documentation and release

- [x] Add the v2.1 glossary and `--doctor` ADR.
- [x] Align README, SPEC, help, platform matrix, and changelog with final implemented behavior.
- [x] Pass Bash lint/tests, native Windows tests, release build, and distribution verification.
- [x] Release `v2.1.0` only from a clean, reviewed, green commit.

## Locked boundaries

- No new runtime dependencies, plugin system, telemetry, automatic repair, or networked doctor checks.
- Bash remains a Bash 3.2-compatible single-file distribution.
- PowerShell 7 remains the native Windows runtime and GitHub Releases remain the sole official channel.
- Existing v2 flags, config keys, module names, exit codes, and layout paths remain compatible.

---

# Fix: skip RPM inventory for empty Linux checks

- [x] Skip `rpm -qa` when `dnf` or `yum` returns status `0` with empty or whitespace-only output. Cover both managers in the check fixture, including installed versions on populated success and parse failure on blank status `100`.
