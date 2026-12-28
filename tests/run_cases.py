#!/usr/bin/env python3
"""Run the Unix test cases side by side, each in a process of its own.

usage: tests/run_cases.py [--jobs N] [--suite NAME] [--list] [FILTER]

Each suite prints its registered cases with --list and runs one of them with
--case NAME DONE_FILE. A case has passed only if its process exits 0 and, as its
last step, wrote its own name to DONE_FILE: one that stops early has not passed.
"""
import argparse
import contextlib
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
ON_WINDOWS = os.name == 'nt'
# Looked up in PATH here, because Windows looks in its own folder first. That
# would start the Bash of WSL instead of Git Bash.
BASH = shutil.which('bash') or 'bash'
SUITES = {
    'cli': [BASH, 'tests/test_cli.sh'],
    'execution': [sys.executable, 'tests/test_execution.py'],
    'release': [BASH, 'tests/test_release.sh'],
}
if ON_WINDOWS:
    # Windows has no process groups. A job holds all that a case starts, even what
    # has lost its parent, and can end it together.
    import ctypes
    from ctypes import wintypes
    KERNEL32 = ctypes.WinDLL('kernel32')
    NTDLL = ctypes.WinDLL('ntdll')
    NTDLL.NtResumeProcess.argtypes = [wintypes.HANDLE]
    CREATE_SUSPENDED = 4
    KERNEL32.CreateJobObjectW.argtypes = [wintypes.LPVOID, wintypes.LPCWSTR]
    KERNEL32.CreateJobObjectW.restype = wintypes.HANDLE
    KERNEL32.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
    KERNEL32.TerminateJobObject.argtypes = [wintypes.HANDLE, wintypes.UINT]
    KERNEL32.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
    KERNEL32.WaitForSingleObject.restype = wintypes.DWORD
    KERNEL32.CloseHandle.argtypes = [wintypes.HANDLE]
# The exit status when no case matches the filter, as unittest and pytest use.
NO_MATCH = 5
# This one waits 30 seconds for the default progress interval and does almost no
# work, so it runs beside the other cases instead of taking the place of one.
MOSTLY_WAITS = 'test_heartbeat_is_live_and_quiet_mode_has_no_helper'
# Started first, so that no long case is left running alone at the end. The
# order changes nothing else, and a name that no longer exists is harmless.
LONGEST_FIRST = (
    MOSTLY_WAITS,
    'still-running messages pause while a command reads keys',
    'test_parent_signals_stop_active_commands',
    'test_instant_commands_never_stall_the_run',
    'still-running messages pause during a raw-mode prompt on a real terminal',
    'test_sigterm_stops_a_tools_own_workers',
)
# Only ends a case that hangs. The longest one takes about 31 seconds.
CASE_LIMIT = 300


class Case:
    def __init__(self, suite, name):
        self.suite = suite
        self.name = name
        self.process = None
        self.job = None
        self.problem = ''

    def start(self, folder):
        """Start with a temp folder, HOME and cache that no other case uses."""
        self.folder = folder
        home = folder / 'home'
        temp = folder / 'tmp'
        home.mkdir(parents=True)
        temp.mkdir()
        # A shared XDG folder would also share the lock that updates takes.
        env = {key: value for key, value in os.environ.items() if not key.startswith('XDG_')}
        env.update(HOME=str(home), TMPDIR=str(temp))
        self.started = time.monotonic()
        options = {}
        if ON_WINDOWS:
            self.job = KERNEL32.CreateJobObjectW(None, None)
            if not self.job:
                sys.exit(f'tests: Windows could not create a job for the case "{self.name}"')
            # It must not start anything before it is in its job.
            options['creationflags'] = CREATE_SUSPENDED
        with (folder / 'output').open('wb') as output:
            self.process = subprocess.Popen(
                SUITES[self.suite] + ['--case', self.name, (folder / 'done').as_posix()], cwd=ROOT, env=env,
                stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT, start_new_session=True,
                **options)
        if ON_WINDOWS:
            handle = int(self.process._handle)
            if not KERNEL32.AssignProcessToJobObject(self.job, handle):
                sys.exit(f'tests: Windows did not let this script control the case "{self.name}"')
            if NTDLL.NtResumeProcess(handle) != 0:
                sys.exit(f'tests: Windows could not resume the case "{self.name}"')

    def finished(self):
        status = self.process.poll()
        self.seconds = time.monotonic() - self.started
        if status is None:
            if self.seconds < CASE_LIMIT:
                return False
            self.stop()
            self.problem = f'still running after {CASE_LIMIT} seconds'
        elif status < 0:
            self.problem = f'ended by {signal.Signals(-status).name}'
        elif status:
            self.problem = f'exit {status}'
        else:
            done = self.folder / 'done'
            if not done.exists() or done.read_text() != self.name:
                self.problem = 'exit 0, but it stopped before its end'
        # A failed leader may have skipped cleanup and left children running.
        # The timeout branch above already stopped its group.
        if status is not None and self.problem:
            self.stop()
        return True

    def stop(self):
        if ON_WINDOWS:
            terminated = KERNEL32.TerminateJobObject(self.job, 1)
            # Assignment may have failed while the process was still suspended.
            self.process.kill()
            self.process.wait()
            # The active count can reach zero before the last child has exited.
            # Wait for the job itself before giving this slot to the next case.
            if not terminated or KERNEL32.WaitForSingleObject(self.job, 30000) != 0:
                sys.exit(f'tests: Windows did not finish stopping the case "{self.name}"')
            return
        # A case ends what it started before it ends itself.
        for sig in (signal.SIGTERM, signal.SIGKILL):
            try:
                os.killpg(self.process.pid, sig)
                self.process.wait(timeout=5)
            except (OSError, subprocess.TimeoutExpired):
                # Already gone. macOS says "not permitted" for that.
                pass

    def close_job(self):
        if self.job:
            KERNEL32.CloseHandle(self.job)
            self.job = None

    def report(self):
        output = (self.folder / 'output').read_text(encoding='utf-8', errors='replace').rstrip('\n')
        print(f'{"FAIL" if self.problem else "ok":4} {self.seconds:6.2f}s  {self.suite}: {self.name}' +
              (f' ({self.problem})' if self.problem else ''))
        for line in output.splitlines():
            print('    | ' + line)
        sys.stdout.flush()


def positive(text):
    value = int(text)
    if value < 1:
        raise ValueError
    return value


def registered(suites):
    cases = []
    for suite in suites:
        listing = subprocess.run(SUITES[suite] + ['--list'], cwd=ROOT, stdin=subprocess.DEVNULL,
                                 stdout=subprocess.PIPE, text=True)
        names = listing.stdout.splitlines()
        if listing.returncode or not names:
            sys.exit(f'tests: could not list the cases of the {suite} suite (exit {listing.returncode})')
        repeated = sorted({name for name in names if names.count(name) > 1})
        if repeated:
            sys.exit(f'tests: the {suite} suite has two cases with one name: {", ".join(repeated)}')
        cases += [Case(suite, name) for name in names]
    return cases


def run(cases, jobs, root):
    """Run every case, at most `jobs` at a time (not counting the one that
    waits, unless jobs is 1), and return those that ended."""
    # A signal is only noted here and acted on below. Otherwise it could arrive
    # between the start of a case and the moment this script knows its process,
    # or cut the cleanup short.
    caught = []
    handlers = {number: signal.signal(number, lambda number, frame: caught.append(number))
                for number in (signal.SIGINT, signal.SIGTERM) if signal.getsignal(number) != signal.SIG_IGN}
    order = {name: index for index, name in enumerate(LONGEST_FIRST)}
    waiting = sorted(cases, key=lambda case: order.get(case.name, len(order)))
    running, ended = [], []

    def has_room():
        return len([case for case in running if jobs == 1 or case.name != MOSTLY_WAITS]) < jobs

    try:
        while waiting or running:
            while waiting and has_room() and not caught:
                case = waiting.pop(0)
                running.append(case)
                case.start(root / str(len(ended) + len(running)))
            if caught:
                break
            time.sleep(.01)
            for case in [case for case in running if case.finished()]:
                running.remove(case)
                ended.append(case)
                case.report()
    finally:
        started = [case for case in running if case.process]
        # A failed wait must not skip the other cases or signal restoration.
        with contextlib.ExitStack() as cleanup:
            for number, handler in handlers.items():
                cleanup.callback(signal.signal, number, handler)
            if ON_WINDOWS:
                for case in ended + running:
                    cleanup.callback(case.close_job)
                # Start stopping all jobs before waiting for any one of them.
                for case in started:
                    KERNEL32.TerminateJobObject(case.job, 1)
            for case in reversed(started):
                cleanup.callback(case.stop)
    if caught:
        raise KeyboardInterrupt if caught[0] == signal.SIGINT else SystemExit(128 + caught[0])
    return ended


def remove(root):
    for folder, _, names in os.walk(root):
        # Some cases take write permission away from folders of their own.
        paths = [folder]
        # Windows does not delete a read-only file, and mkfifo in Git Bash makes
        # one. Elsewhere this would change the programs that links point to.
        if ON_WINDOWS:
            paths += [os.path.join(folder, name) for name in names]
        for path in paths:
            with contextlib.suppress(OSError):
                os.chmod(path, 0o700)
    shutil.rmtree(root, ignore_errors=True)


def main():
    parser = argparse.ArgumentParser(description='Run the Unix test cases side by side.')
    parser.add_argument('--jobs', '-j', type=positive, default=os.environ.get('UPDATES_TEST_JOBS') or None,
                        help='cases to run at once (default: UPDATES_TEST_JOBS, or one per CPU); 1 for debugging')
    parser.add_argument('--suite', action='append', choices=SUITES, help='run only this suite (repeatable)')
    parser.add_argument('--list', action='store_true', help='print the registered cases and exit')
    parser.add_argument('filter', nargs='?', default='', help='run only cases whose name contains this text')
    options = parser.parse_args()
    if hasattr(os, 'sched_getaffinity'):
        cpus = len(os.sched_getaffinity(0))
    else:
        cpus = os.cpu_count() or 1
    jobs = options.jobs or cpus
    # A case may print what this output cannot show, and that must not end the run.
    sys.stdout.reconfigure(errors='replace')

    suites = options.suite or list(SUITES)
    if ON_WINDOWS and 'execution' in suites:
        print('SKIP: the execution suite needs Unix terminals, so its cases do not run on Windows.', file=sys.stderr)
        suites = [suite for suite in suites if suite != 'execution']
    cases = [case for case in registered(suites) if options.filter in case.name]
    if not cases:
        print(f'No Unix case matched: {options.filter}', file=sys.stderr)
        return NO_MATCH
    if options.list:
        for case in cases:
            print(f'{case.suite}: {case.name}')
        return 0

    def terminate(number, frame):
        raise SystemExit(128 + number)

    signal.signal(signal.SIGTERM, terminate)
    started = time.monotonic()
    root = Path(tempfile.mkdtemp(prefix='updates-tests-'))
    try:
        ended = run(cases, jobs, root)
    finally:
        # Windows keeps the files of a stopped case open for a moment.
        limit = time.monotonic() + 30
        remove(root)
        while root.exists() and time.monotonic() < limit:
            time.sleep(.1)
            remove(root)
        if root.exists():
            print(f'tests: could not remove {root}', file=sys.stderr)

    failed = [case for case in ended if case.problem]
    print(f'\n{len(ended)} of {len(cases)} registered cases ran in {time.monotonic() - started:.1f}s '
          f'(jobs: {jobs}): {len(ended) - len(failed)} passed, {len(failed)} failed')
    for case in failed:
        print(f'FAILED {case.suite}: {case.name} ({case.problem})')
    if len(ended) != len(cases):
        print('FAILED not every registered case ran')
    return 1 if failed or len(ended) != len(cases) else 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print('Interrupted.', file=sys.stderr)
        sys.exit(130)
