# Agent Guide

This repo is a small Bash CLI utility for **macOS + Linux**. Keep changes minimal, safe, and easy to reason about.

Source-of-truth docs:

- `SPEC.md`: living contract for flags/output/modules.
- `PLAN.md`: living execution checklist (keep it updated as work lands).
- `CONTEXT.md`: implementation-free domain vocabulary.

## Development workflow

- Validate: `./scripts/lint.sh` (runs `bash -n`, `shellcheck`, `shfmt -d`).
- Test while you work: only the cases you affect, with `./tests/test_cli.sh "<part of a test name>"`, `python3 tests/test_execution.py -k <name>`, or `tests/test_windows_native.ps1 -Filter <regex>` on Windows. Check that the output names a test: a filter that matches nothing can still pass.
- Test before you push: `./scripts/test.sh`, once per commit. On macOS and Linux it skips the Windows tests, so for a `.ps1` change, wait for the pull request's Windows CI job. A docs-only change needs no test run.
- Handing work to a reviewer or another agent: name the commit and the checks that passed on it. The reviewer builds on that result and runs only the cases that test their own findings.
- Prefer small, focused commits with Conventional Commits (e.g. `feat:`, `fix:`, `docs:`, `chore(ci):`).
- Prefer using `committer "message" <paths...>` for clean, scoped commits.

## Script conventions (`updates`)

- Don’t print success messages for failed commands.
- Add new functionality as a module function (`module_<name>()`) and register it with one `MODULE_REGISTRY` line in `updates` and one `$script:ModuleRegistry` entry in `updates-main.ps1`.
- Modules must be auto-detected (skip gracefully if the backing command is missing), unless `--only` is used (then missing deps are an error).
- Keep output stable and easy to parse; prefer `--no-emoji` in tests.
- Bash compatibility: assume macOS system Bash (3.2). Avoid Bash 4+ features.
- `--json` contract: stdout must be JSONL-only; route human output to stderr.
- `--doctor` must remain local-only and read-only; warnings exit `0`, failed checks exit `1`.
- Test cases run side by side, each with its own temp folder and `HOME`. Set up what a case needs inside it; nothing carries over from another case. Give a wait for a stub to start a long limit that only ends a hang, and keep short limits for what the case checks. Use `--jobs 1` (`-Jobs 1` on Windows) to debug.

## Releases / versioning

- Use SemVer tags: `vX.Y.Z`.
- Keep `UPDATES_VERSION` in `updates` aligned with the latest release tag.
- Add a `CHANGELOG.md` entry for each release.
- Use `./scripts/release.sh X.Y.Z` when cutting a release (verifies invariants + runs lint/tests).
- Keep release version/tag, Unix payload, Windows payload, and changelog validation in `release_validate_invariants`; do not duplicate parsers in workflows.

## Safety

- Avoid changing user environments unexpectedly. Default behavior should remain predictable.
- Prefer `--dry-run` support for anything that might mutate state.

## Self-Correction Log

- 2026-03-09: For installed-copy verification, stub module commands like `brew`; `--dry-run` disables self-update and non-stubbed runs can escape into real tool execution.

## Structural Conventions

### Section markers

Every logical section starts with a triple-hash banner:

```bash
###############################################################################
# SECTION: <name> — <description>
###############################################################################
```

Run `grep '^# SECTION:' updates` for the table of contents.

### Adding boolean config keys

Use `config_set_bool`:

```bash
MY_KEY)
    config_set_bool MY_KEY "$val" MY_VARIABLE
    ;;
```

### 500-line exception

The `updates` script intentionally exceeds 500 lines. The single-file distribution model (self-update, make install, curl) prevents splitting. Keep code DRY and use section markers for navigation.
