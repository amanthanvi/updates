#!/usr/bin/env python3
"""Subprocess regressions using isolated, marker-controlled command stubs."""
import base64
import fcntl
import functools
import http.server
import json
import os
from pathlib import Path
import pty
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import termios
import threading
import time
import unittest


ROOT = Path(__file__).resolve().parents[1]
STUB = r'''
import json, os, pathlib, subprocess, sys, time
root = pathlib.Path(os.environ['PROBE_DIR'])
name = pathlib.Path(sys.argv[0]).name
args = sys.argv[1:]
with (root / 'calls').open('a') as stream:
    stream.write(json.dumps([name] + args) + '\n')
mode = os.environ['PROBE_MODE']
def start_worker(stubborn=False):
    # A worker two levels down, like the ones Homebrew starts.
    ignore = 'signal.signal(signal.SIGTERM, signal.SIG_IGN); ' if stubborn else ''
    code = ('import os, pathlib, signal, sys, time; ' + ignore + 'r = pathlib.Path(sys.argv[1]); '
            '(r / "child.pid").write_text(str(os.getpid())); (r / "worker.ready").touch(); '
            'time.sleep(15); (r / "worker.finished").touch()')
    subprocess.Popen(['/bin/sh', '-c', '"$0" -c "$1" "$2"; exit', sys.executable, code, str(root)])
    while not (root / 'worker.ready').exists():
        time.sleep(.02)
    (root / 'ready').touch()
def pause():
    (root / 'child.pid').write_text(str(os.getpid()))
    print('stub diagnostic before completion', file=sys.stderr, flush=True)
    (root / 'ready').touch()
    while not (root / 'release').exists():
        time.sleep(.02)
if name == 'sleep':
    with (root / 'timer.pids').open('a') as stream:
        stream.write(str(os.getpid()) + '\n')
    os.execv('/bin/sleep', ['/bin/sleep'] + args)
elif name == 'uname':
    print('Darwin')
elif name == 'brew':
    if args == ['update']:
        (root / 'brew-no-ask').write_text(os.environ.get('HOMEBREW_NO_ASK', '<unset>'))
        if mode == 'brew130':
            sys.exit(130)
        if mode == 'pty':
            print('Type confirmation:', flush=True)
            (root / 'ready').touch()
            if input() != 'confirmed':
                sys.exit(7)
            (root / 'answered').touch()
        elif mode in ('nested', 'nested-stubborn', 'cleans-up'):
            start_worker(stubborn=mode == 'nested-stubborn')
            try:
                time.sleep(30)
            except KeyboardInterrupt:
                if mode == 'cleans-up':
                    time.sleep(.6)
                    (root / 'cleaned').touch()
                sys.exit(130)
        else:
            pause()
elif name == 'ncu':
    if args[:1] == ['--help']:
        print('--enginesNode')
    else:
        if mode == 'ncu':
            pause()
        print('{"execution-probe":"2.0.0"}')
elif name == 'npm':
    if args[:1] == ['ls']:
        pass
    elif '--dry-run' in args:
        if mode == 'preflight':
            pause()
    else:
        if mode == 'npm-descendant':
            child = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])
            (root / 'descendant.pid').write_text(str(child.pid))
            print('inherited descriptor diagnostic', file=sys.stderr, flush=True)
            (root / 'ready').touch()
        else:
            pause()
        sys.exit(19 if mode == 'npm-fail' else 0)
elif name in ('python', 'python3'):
    if args[:1] == ['-c']:
        if 'EXTERNALLY-MANAGED' in args[1]:
            print('1' if mode == 'pip-help' else '0')
        else:
            os.execv(os.environ['REAL_PYTHON'], [os.environ['REAL_PYTHON']] + args)
    elif args[:2] == ['-m', 'pip']:
        if '--version' in args:
            if mode == 'pip-version':
                pause()
            print('pip 25.0')
        elif '--editable' in args:
            print('[]')
        elif 'list' in args:
            if mode in ('pip-scheduler', 'pip-nested'):
                print(json.dumps([{'name': name} for name in ('first', 'second', 'third')]))
            else:
                print('[{"name":"execution-probe"}]')
        elif 'install' in args:
            if mode == 'pip-nested':
                if args[-1] == 'first':
                    start_worker()
                    time.sleep(30)
                if args[-1] == 'second':
                    while not (root / 'ready').exists():
                        time.sleep(.02)
                    sys.exit(130 if (root / 'second-interrupted').exists() else 0)
            elif mode == 'pip-scheduler' and args[-1] != 'first':
                (root / (args[-1] + '.started')).touch()
                print('scheduler ' + args[-1] + ' complete', flush=True)
            else:
                pause()
        else:
            sys.exit(3)
    else:
        sys.exit(4)
else:
    sys.exit(5)
'''


class ExecutionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='updates-execution-')
        self.root = Path(self.temp.name)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.command_tmp = self.root / 'tmp'
        self.command_tmp.mkdir()
        install_bin = self.root / 'home' / 'bin'
        install_bin.mkdir(parents=True)
        self.script = install_bin / 'updates'
        self.script.write_bytes((ROOT / 'updates').read_bytes())
        self.script.chmod(0o755)
        self.processes = []
        self.handles = []
        self.env = {key: value for key, value in os.environ.items()
                    if key not in ('BASH_ENV', 'ENV', 'ZSH', 'ZSH_CUSTOM', 'NVM_DIR',
                                   'FNM_DIR', 'FNM_MULTISHELL_PATH', 'PYTHONPATH',
                                   'PYTHONHOME') and not key.startswith('UPDATES_')}
        self.env.update(HOME=str(self.root / 'home'), PATH=str(self.bin) + ':/usr/bin:/bin:/usr/sbin:/sbin',
                        PROBE_DIR=str(self.root), REAL_PYTHON=sys.executable, TMPDIR=str(self.command_tmp),
                        UPDATES_SELF_UPDATE='0')
        self.env.pop('HOMEBREW_NO_ASK', None)
        for name in ('uname', 'brew', 'ncu', 'npm', 'python', 'python3', 'sleep'):
            path = self.bin / name
            path.write_text('#!' + sys.executable + '\n' + STUB)
            path.chmod(0o755)

    def tearDown(self):
        (self.root / 'release').touch()
        for process in self.processes:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=2)
        marker = self.root / 'child.pid'
        if marker.exists():
            pid = int(marker.read_text())
            if self.alive(pid):
                os.kill(pid, signal.SIGTERM)
        descendant = self.root / 'descendant.pid'
        if descendant.exists() and self.alive(int(descendant.read_text())):
            os.kill(int(descendant.read_text()), signal.SIGTERM)
        for pid in self.timer_pids():
            if self.alive(pid):
                os.kill(pid, signal.SIGTERM)
        for handle in self.handles:
            handle.close()
        self.temp.cleanup()

    def module_calls(self):
        return [json.loads(line) for line in self.output('calls').splitlines()
                if json.loads(line)[0] != 'sleep']

    def timer_pids(self):
        return [int(line) for line in self.output('timer.pids').splitlines()]

    @staticmethod
    def alive(pid):
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return False
        try:
            # Without an init process, an exited orphan stays as a zombie.
            return Path(f'/proc/{pid}/stat').read_text().rpartition(')')[2].split()[0] != 'Z'
        except OSError:
            return Path('/proc/self').exists() is False

    @staticmethod
    def children(process):
        if Path('/proc/self/stat').exists():
            # A small Linux system may have no ps.
            found = []
            for path in Path('/proc').glob('[0-9]*/stat'):
                try:
                    if path.read_text().rpartition(')')[2].split()[1] == str(process.pid):
                        found.append(int(path.parent.name))
                except OSError:
                    pass
            return found
        rows = subprocess.check_output(['ps', '-A', '-o', 'pid=', '-o', 'ppid='], text=True)
        return [int(pid) for pid, parent in map(str.split, rows.splitlines())
                if int(parent) == process.pid]

    def until(self, predicate, timeout=5):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            if predicate():
                return
            time.sleep(.02)
        self.fail('Timed out waiting for stub condition; stdout=' + self.output('stdout') +
                  '; stderr=' + self.output('stderr'))

    def output(self, name):
        path = self.root / name
        return path.read_text() if path.exists() else ''

    def start(self, mode, module, extra=(), tty=None, color=False, tty_streams=('stdout', 'stderr'),
              controlling=False):
        def control():
            # Make the pseudo-terminal deliver Ctrl+C to this session. A test
            # runner may itself have been started with SIGINT ignored.
            fcntl.ioctl(0, termios.TIOCSCTTY, 0)
            signal.signal(signal.SIGINT, signal.SIG_DFL)

        env = dict(self.env, PROBE_MODE=mode)
        if color:
            env['TERM'] = 'xterm-256color'
            env.pop('NO_COLOR', None)
        streams = {}
        for name in ('stdout', 'stderr'):
            handle = (self.root / name).open('wb')
            self.handles.append(handle)
            streams[name] = tty if tty is not None and name in tty_streams else handle
        flags = ['--no-config', '--no-self-update', '--no-emoji']
        if not color:
            flags.append('--no-color')
        command = ['/bin/bash', str(self.script)] + flags + ['--only', module] + list(extra)
        if controlling:
            # As in real use, a shell holds the terminal and outlives the run.
            # Otherwise the kernel would end leftover workers with the session.
            command = ['/bin/sh', '-c', 'trap : INT; "$@"; echo $? >"$PROBE_DIR/status"; read -r line',
                       'sh'] + command
        process = subprocess.Popen(command, env=env,
                                   stdin=tty if tty is not None else subprocess.DEVNULL,
                                   stdout=streams['stdout'], stderr=streams['stderr'],
                                   start_new_session=True,
                                   preexec_fn=control if tty is not None and controlling else None)
        self.processes.append(process)
        return process

    def test_parent_signals_stop_active_commands(self):
        for mode, module in (('brew', 'brew'), ('ncu', 'node'),
                             ('preflight', 'node'), ('pip', 'python'),
                             ('pip-version', 'python'), ('pip-help', 'python')):
            for sig, status in ((signal.SIGINT, 130), (signal.SIGTERM, 143)):
                with self.subTest(mode=mode, signal=sig):
                    for name in ('ready', 'release', 'child.pid', 'calls', 'timer.pids'):
                        (self.root / name).unlink(missing_ok=True)
                    process = self.start(mode, module)
                    self.until(lambda: (self.root / 'ready').exists())
                    pid = int((self.root / 'child.pid').read_text())
                    calls = self.module_calls()
                    process.send_signal(sig)
                    self.assertEqual(process.wait(timeout=5), status)
                    self.until(lambda: not self.alive(pid))
                    self.until(lambda: not any(self.alive(timer) for timer in self.timer_pids()))
                    self.assertEqual(self.module_calls(), calls, 'Commands ran after cancellation')
                    self.assertIn('Interrupted', self.output('stderr'))
                    self.assertEqual(list(self.command_tmp.glob('updates-command.*')), [],
                                     'Command temporary directories survived cancellation')

    def test_interactive_stdin_is_preserved(self):
        master, slave = pty.openpty()
        try:
            process = self.start('pty', 'brew', tty=slave)
            os.close(slave)
            slave = None
            self.until(lambda: (self.root / 'ready').exists())
            os.write(master, b'confirmed\n')
            self.assertEqual(self.wait_reading(process, master, 5), 0)
            self.assertTrue((self.root / 'answered').exists())
        finally:
            os.close(master)
            if slave is not None:
                os.close(slave)

    def test_json_colors_follow_the_human_stream(self):
        # Human output goes to stderr under --json, so only a terminal on
        # stderr may receive ANSI colors; JSONL on stdout never does.
        for tty_stream, file_stream in (('stdout', 'stderr'), ('stderr', 'stdout')):
            with self.subTest(tty=tty_stream):
                master, slave = pty.openpty()
                try:
                    process = self.start('brew', 'brew', ('--json', '--dry-run'), tty=slave,
                                         color=True, tty_streams=(tty_stream,))
                    os.close(slave)
                    slave = None
                    # Drain while running: an unread pty blocks the writer, and
                    # macOS drops buffered pty output once the slave closes.
                    terminal = b''
                    deadline = time.monotonic() + 5
                    while time.monotonic() < deadline:
                        if select.select([master], [], [], .05)[0]:
                            try:
                                chunk = os.read(master, 4096)
                            except OSError:
                                break
                            if not chunk:
                                break
                            terminal += chunk
                        elif process.poll() is not None:
                            break
                    self.assertEqual(process.wait(timeout=5), 0)
                finally:
                    os.close(master)
                    if slave is not None:
                        os.close(slave)
                redirected = (self.root / file_stream).read_bytes()
                self.assertNotIn(b'\x1b', redirected)
                if tty_stream == 'stderr':
                    self.assertIn(b'\x1b[', terminal, 'Expected colored human output on a TTY')
                else:
                    self.assertNotIn(b'\x1b', terminal, 'JSONL stdout must stay uncolored')

    def test_terminal_group_interrupt_stops_runner(self):
        process = self.start('brew', 'brew,node')
        self.until(lambda: (self.root / 'ready').exists())
        pid = int((self.root / 'child.pid').read_text())
        # The fixture owns this newly created session and its process group.
        os.killpg(process.pid, signal.SIGINT)
        self.assertEqual(process.wait(timeout=5), 130)
        self.until(lambda: not self.alive(pid))
        self.until(lambda: not any(self.alive(timer) for timer in self.timer_pids()))
        self.assertNotIn('"ncu"', self.output('calls'))

    @staticmethod
    def wait_reading(process, master, timeout):
        """Wait for a process while reading its terminal: output that nobody
        reads can keep it from exiting."""
        deadline = time.monotonic() + timeout
        while process.poll() is None and time.monotonic() < deadline:
            if select.select([master], [], [], .05)[0]:
                try:
                    os.read(master, 4096)
                except OSError:
                    time.sleep(.05)
        return process.wait(timeout=1)

    def press_ctrl_c(self, mode, module='brew,node', extra=(), key=b'\x03'):
        """Type Ctrl+C on a real terminal while a tool and its worker run."""
        status = self.root / 'status'
        status.unlink(missing_ok=True)
        master, slave = pty.openpty()
        process = self.start(mode, module, extra, tty=slave, controlling=True)
        os.close(slave)
        try:
            self.until(lambda: (self.root / 'ready').exists())
            started = time.monotonic()
            os.write(master, key)
            # Drain the terminal: an unread pseudo-terminal can block its writer.
            while not self.output('status') and time.monotonic() - started < 9:
                if select.select([master], [], [], .05)[0]:
                    os.read(master, 4096)
            elapsed = time.monotonic() - started
            self.assertEqual(self.output('status').strip(), '130')
            # It got Ctrl+C too, and may still be exiting. Left alone, it would
            # run for 15 seconds.
            self.until(lambda: not self.alive(int(self.output('child.pid'))), timeout=1)
            return elapsed
        finally:
            # Ends the shell that holds the terminal.
            os.close(master)
            process.wait(timeout=5)

    def test_ctrl_c_stops_a_tools_own_workers(self):
        self.assertLess(self.press_ctrl_c('nested'), 2.5)
        self.assertNotIn('"ncu"', self.output('calls'))

    def test_interrupting_parallel_pip_stops_its_workers(self):
        self.assertLess(self.press_ctrl_c('pip-nested', 'python', ('--parallel', '2')), 2.5)
        # One worker that ends as if interrupted stops the others at once: the
        # terminal has not told them anything, so there is nothing to wait for.
        for name in ('ready', 'worker.ready', 'child.pid'):
            (self.root / name).unlink()
        (self.root / 'second-interrupted').touch()
        self.assertLess(self.press_ctrl_c('pip-nested', 'python', ('--parallel', '2'), key=b' '), 2.5)

    def test_a_run_started_ignoring_ctrl_c_is_not_interrupted(self):
        process = subprocess.Popen(
            ['/bin/bash', str(self.script), '--no-config', '--no-self-update', '--only', 'brew'],
            env=dict(self.env, PROBE_MODE='brew'), stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True,
            preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_IGN))
        self.processes.append(process)
        self.until(lambda: (self.root / 'ready').exists())
        os.killpg(process.pid, signal.SIGINT)
        time.sleep(.3)
        self.assertIsNone(process.poll())
        (self.root / 'release').touch()
        self.assertEqual(process.wait(timeout=5), 0)

    def test_ctrl_c_lets_a_tool_clean_up(self):
        self.press_ctrl_c('cleans-up')
        self.assertTrue((self.root / 'cleaned').exists(), 'The tool was killed during its cleanup')

    def test_sigterm_stops_a_tools_own_workers(self):
        for mode in ('nested', 'nested-stubborn'):
            with self.subTest(mode=mode):
                for name in ('ready', 'worker.ready', 'child.pid'):
                    (self.root / name).unlink(missing_ok=True)
                process = self.start(mode, 'brew')
                self.until(lambda: (self.root / 'ready').exists())
                process.send_signal(signal.SIGTERM)
                self.assertEqual(process.wait(timeout=10), 143)
                self.until(lambda: not self.alive(int(self.output('child.pid'))), timeout=1)
                self.assertFalse((self.root / 'worker.finished').exists())

    def test_child_interrupt_status_stops_later_modules(self):
        process = self.start('brew130', 'brew,node')
        self.assertEqual(process.wait(timeout=5), 130)
        self.assertNotIn('"ncu"', self.output('calls'))
        self.assertNotIn('"upgrade"', self.output('calls'))

    def test_brew_no_ask_is_scoped_to_noninteractive_mode(self):
        for extra, expected in (((), '<unset>'), (('-n',), '1')):
            with self.subTest(extra=extra):
                for name in ('ready', 'release'):
                    (self.root / name).unlink(missing_ok=True)
                process = self.start('brew', 'brew', extra)
                self.until(lambda: (self.root / 'ready').exists())
                self.assertEqual(self.output('brew-no-ask'), expected)
                (self.root / 'release').touch()
                self.assertEqual(process.wait(timeout=5), 0)

    def test_heartbeat_is_live_and_quiet_mode_has_no_helper(self):
        process = self.start('brew', 'brew')
        self.until(lambda: (self.root / 'ready').exists())
        self.until(lambda: 'still running (' in self.output('stdout'), timeout=35)
        self.assertIsNone(process.poll(), 'Heartbeat only appeared after completion')
        self.assertIn('Ctrl+C to cancel', self.output('stdout'))
        helpers = [pid for pid in self.children(process) if pid != int(self.output('child.pid'))]
        self.assertEqual(len(helpers), 1, 'Expected one heartbeat helper')
        # Stopping a timer process takes a signal, which it can miss as it starts.
        self.assertEqual(self.timer_pids(), [], 'The heartbeat started a timer process')
        (self.root / 'release').touch()
        self.assertEqual(process.wait(timeout=5), 0, self.output('stdout') + self.output('stderr'))
        self.assertFalse(self.alive(helpers[0]), 'The heartbeat helper outlived the run')
        for name in ('ready', 'release'):
            (self.root / name).unlink(missing_ok=True)
        quiet = self.start('brew', 'brew', ('--log-level', 'warn'))
        self.until(lambda: (self.root / 'ready').exists())
        time.sleep(.15)
        self.assertEqual(self.children(quiet), [int(self.output('child.pid'))],
                         'Quiet command started a heartbeat helper')
        (self.root / 'release').touch()
        self.assertEqual(quiet.wait(timeout=5), 0)
        self.assertNotIn('still running', self.output('stdout'))
        self.assertNotIn('still running', self.output('stderr'))

    def killed_run_leaves_no_helpers(self, mode, module, count):
        # Nothing can tell the helpers to stop when updates itself is killed, for
        # example with kill -9 or by a system that is out of memory.
        self.env['UPDATES_PROGRESS_INTERVAL'] = '1'
        process = self.start(mode, module)
        self.until(lambda: (self.root / 'ready').exists())
        tool = int(self.output('child.pid'))
        helpers = []

        def started():
            helpers[:] = [pid for pid in self.children(process) if pid != tool]
            return len(helpers) == count

        self.until(started)
        process.kill()
        process.wait(timeout=5)
        try:
            self.until(lambda: not any(map(self.alive, helpers)))
            self.assertTrue(self.alive(tool), 'The helpers ended with the tool, not with the run')
        finally:
            for pid in filter(self.alive, helpers):
                os.kill(pid, signal.SIGKILL)

    def test_progress_helper_ends_when_the_run_is_killed(self):
        self.killed_run_leaves_no_helpers('brew', 'brew', 1)

    def test_log_helper_ends_when_the_run_is_killed(self):
        self.killed_run_leaves_no_helpers('npm-fail', 'node', 2)

    def test_instant_commands_never_stall_the_run(self):
        # A command can end before its heartbeat helper has started. Each run
        # must still exit and close its output at once, not after the interval.
        brew = self.bin / 'brew'
        brew.unlink()
        if Path('/usr/bin/true').exists():
            brew.symlink_to('/usr/bin/true')
        else:
            brew.write_text('#!/bin/sh\n')
            brew.chmod(0o755)
        # With SIGINT ignored, as under "updates &" in a script, macOS starts the
        # command without zsh, so it ends even sooner.
        for sigint in [signal.SIG_DFL, signal.SIG_IGN] * 25:
            result = subprocess.run(['/bin/bash', str(self.script), '--no-config', '--no-self-update',
                                     '--no-emoji', '--no-color', '--only', 'brew'],
                                    env=dict(self.env, PROBE_MODE='brew'), stdin=subprocess.DEVNULL,
                                    capture_output=True, text=True, timeout=10,
                                    preexec_fn=lambda: signal.signal(signal.SIGINT, sigint))
            self.assertEqual((result.returncode, result.stderr), (0, ''))

    def test_live_npm_stderr_and_json_log_file(self):
        logfile = self.root / 'updates.log'
        process = self.start('npm-fail', 'node', ('--json', '--log-file', str(logfile)))
        self.until(lambda: (self.root / 'ready').exists())
        self.until(lambda: 'stub diagnostic before completion' in self.output('stderr'))
        self.assertIsNone(process.poll(), 'Diagnostic only became visible after completion')
        (self.root / 'release').touch()
        self.assertEqual(process.wait(timeout=5), 1)
        self.until(lambda: 'stub diagnostic before completion' in self.output('updates.log'))
        rows = [json.loads(line) for line in self.output('stdout').splitlines()]
        summary = next(row for row in rows if row['event'] == 'summary')
        self.assertEqual(summary['fail'], 1)
        self.assertEqual(summary['failures'], ['node'])
        # Streamed once; the error and the recap quote it.
        self.assertEqual(self.output('stderr').splitlines().count('stub diagnostic before completion'), 1)
        error = next(row for row in rows if row['event'] == 'error')
        self.assertIn('stub diagnostic before completion', error['message'])
        self.assertNotIn('"event":', self.output('updates.log'))
        self.assertEqual(list(self.command_tmp.glob('updates-command.*')), [],
                         'Command temporary directories survived streaming completion')

    def test_inherited_npm_stderr_does_not_block_completion(self):
        process = self.start('npm-descendant', 'node')
        self.until(lambda: (self.root / 'ready').exists())
        descendant = int((self.root / 'descendant.pid').read_text())
        self.assertEqual(process.wait(timeout=5), 0, self.output('stderr'))
        self.assertTrue(self.alive(descendant), 'Fixture descendant did not retain its descriptor')
        self.assertIn('inherited descriptor diagnostic', self.output('stderr'))
        self.assertEqual(list(self.command_tmp.glob('updates-command.*')), [],
                         'Command temporary directories survived inherited-stderr completion')
        # This independently started fixture process is intentionally not the
        # updater's direct child. tearDown terminates its recorded PID.

    def test_log_file_does_not_wait_for_a_tools_background_process(self):
        tool = self.bin / 'claude'
        tool.write_text('#!/bin/sh\nsleep 20 </dev/null >/dev/null 2>&1 &\n'
                        'echo $! >"$PROBE_DIR/descendant.pid"\n')
        tool.chmod(0o755)
        (self.bin / 'sleep').unlink()
        for name, extra in (('plain', ()), ('json', ('--json',))):
            with self.subTest(name):
                process = subprocess.Popen(
                    ['/bin/bash', str(self.script), '--no-config', '--no-self-update', '--only', 'claude',
                     '--log-file', str(self.root / (name + '.log'))] + list(extra),
                    env=dict(self.env, PROBE_MODE='log-file'), stdin=subprocess.DEVNULL,
                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
                self.processes.append(process)
                # Reads until every process holding the output pipe closes it.
                process.communicate(timeout=10)
                self.assertEqual(process.returncode, 0)
                marker = self.root / 'descendant.pid'
                descendant = int(marker.read_text())
                self.assertTrue(self.alive(descendant), 'The background process ended too early')
                os.kill(descendant, signal.SIGTERM)
                marker.unlink()

    def test_parallel_pip_reuses_finished_worker_before_first_completes(self):
        process = self.start('pip-scheduler', 'python', ('--parallel', '2'))
        self.until(lambda: (self.root / 'ready').exists())
        first_pid = int((self.root / 'child.pid').read_text())
        self.until(lambda: (self.root / 'second.started').exists())
        self.until(lambda: 'scheduler second complete' in self.output('stdout'))
        self.until(lambda: (self.root / 'third.started').exists())
        self.assertTrue(self.alive(first_pid), 'First worker stopped before its release')
        self.assertIsNone(process.poll())
        self.assertIn('python: finished second', self.output('stdout'))
        self.assertNotIn('python: finished first', self.output('stdout'))
        (self.root / 'release').touch()
        self.assertEqual(process.wait(timeout=5), 0, self.output('stderr'))
        self.until(lambda: not self.alive(first_pid))

    def test_pip_background_and_discovery_are_noninteractive(self):
        for extra in ((), ('-n',)):
            with self.subTest(extra=extra):
                for name in ('ready', 'release', 'calls'):
                    (self.root / name).unlink(missing_ok=True)
                process = self.start('pip', 'python', extra)
                self.until(lambda: (self.root / 'ready').exists())
                calls = [json.loads(line) for line in self.output('calls').splitlines()]
                installs = [call for call in calls if 'install' in call]
                self.assertTrue(installs)
                self.assertTrue(all('--no-input' in call for call in installs))
                if extra:
                    queries = [call for call in calls if 'list' in call]
                    self.assertTrue(queries)
                    self.assertTrue(all('--no-input' in call for call in queries))
                (self.root / 'release').touch()
                self.assertEqual(process.wait(timeout=5), 0)

    def git(self, *args, cwd=None):
        return subprocess.run(('git',) + args, cwd=cwd or self.root, env=self.env, check=True,
                              stdin=subprocess.DEVNULL, capture_output=True, text=True).stdout.strip()

    def make_repos(self, *names):
        """Clone aman-<name>-setup for each name, each from a remote of its own."""
        config = self.root / 'gitconfig'
        config.write_text('[user]\n\tname = Updates-Test\n\temail = updates-test@example.invalid\n'
                          '[init]\n\tdefaultBranch = main\n')
        self.env.update(GIT_CONFIG_GLOBAL=str(config), GIT_CONFIG_NOSYSTEM='1')
        for name in ('GIT_ASKPASS', 'SSH_ASKPASS', 'GIT_SSH', 'GIT_SSH_COMMAND', 'GIT_TERMINAL_PROMPT'):
            self.env.pop(name, None)
        seed = self.root / 'seed'
        if not seed.exists():
            self.git('init', '-q', str(seed))
            (seed / 'file').write_text('1\n')
            self.git('add', '.', cwd=seed)
            self.git('commit', '-q', '-m', 'first', cwd=seed)
        for name in names:
            self.git('clone', '-q', '--bare', str(seed), str(self.root / (name + '.git')))
            self.git('clone', '-q', str(self.root / (name + '.git')), str(self.repo(name)))

    def repo(self, name):
        return self.root / 'home' / 'GitRepos' / f'aman-{name}-setup'

    def run_updates(self, module, *extra, timeout=20):
        for name in ('stdout', 'stderr'):
            (self.root / name).unlink(missing_ok=True)
        return self.start('git', module, extra).wait(timeout=timeout)

    def commit(self, name, text='more\n'):
        """Add a commit to the remote of a repo."""
        work = self.root / 'work'
        self.git('clone', '-q', str(self.root / (name + '.git')), str(work))
        with (work / 'file').open('a') as stream:
            stream.write(text)
        self.git('commit', '-q', '-a', '-m', 'more', cwd=work)
        self.git('push', '-q', cwd=work)
        shutil.rmtree(work)

    def post_pull(self, name, body):
        script = self.repo(name) / 'scripts' / 'update.sh'
        script.parent.mkdir()
        script.write_text('#!/bin/sh\n' + body)
        script.chmod(0o755)

    def slow_remotes(self, *names):
        """Make these repos' remotes log each fetch, and answer once the file
        "release" exists. One in "hang.<name>" never answers."""
        server = self.root / 'upload-pack'
        server.write_text('#!/bin/sh\nname=$(basename "$1" .git)\n'
                          'echo "start $name $$" >>"$PROBE_DIR/fetches"\n'
                          'while [ ! -e "$PROBE_DIR/release" ] || [ -e "$PROBE_DIR/hang.$name" ]; do\n'
                          '  /bin/sleep .02\ndone\n'
                          'git-upload-pack "$@"; status=$?\n'
                          'echo "end $name $$" >>"$PROBE_DIR/fetches"\nexit $status\n')
        server.chmod(0o755)
        for name in names:
            self.git('config', 'remote.origin.uploadpack', str(server), cwd=self.repo(name))

    def fetches(self, event='start'):
        """The repos whose fetch has started or ended, and the server's PIDs."""
        return [(line.split()[1], int(line.split()[2])) for line in self.output('fetches').splitlines()
                if line.startswith(event)]

    def most_at_once(self):
        running = most = 0
        for line in self.output('fetches').splitlines():
            running += 1 if line.startswith('start') else -1
            most = max(most, running)
        return most

    def assert_nothing_left(self):
        self.until(lambda: not any(self.alive(pid) for _, pid in self.fetches()), timeout=1)
        self.assertEqual(list(self.command_tmp.glob('updates-command.*')), [])

    def test_check_fetches_four_repos_at_a_time(self):
        names = ['a', 'b', 'c', 'd', 'e', 'f']
        self.make_repos(*names)
        self.slow_remotes(*names)
        for name in ('e', 'b'):
            self.commit(name)
        shutil.rmtree(self.root / 'c.git')
        process = self.start('git', 'repos', ('--check', '--json'))
        self.until(lambda: len(self.fetches()) == 4)
        time.sleep(.3)
        self.assertEqual(sorted(name for name, _ in self.fetches()), ['a', 'b', 'c', 'd'])
        (self.root / 'release').touch()
        self.assertEqual(process.wait(timeout=15), 1)
        self.assertEqual(self.most_at_once(), 4)
        rows = [json.loads(line) for line in self.output('stdout').splitlines()]
        self.assertEqual([row['package'] for row in rows if row['event'] == 'outdated'],
                         ['aman-b-setup', 'aman-e-setup'])
        result = next(row for row in rows if row['event'] == 'check_result')
        self.assertRegex(result['message'], r"^aman-c-setup: .*c\.git' does not appear to be a git repository$")
        self.assert_nothing_left()

    def test_check_of_worktrees_that_share_refs(self):
        # Both fetches update the same refs, so one can fail on the other's lock.
        self.make_repos('main')
        self.git('push', '-q', 'origin', 'main:side', cwd=self.repo('main'))
        self.git('worktree', 'add', '-q', '-b', 'side', str(self.repo('side')), 'origin/side', cwd=self.repo('main'))
        for _ in range(3):
            self.commit('main')
            self.git('--git-dir', str(self.root / 'main.git'), 'branch', '-f', 'side', 'main')
            self.assertEqual(self.run_updates('repos', '--check'), 3, self.output('stdout') + self.output('stderr'))
            self.assertIn('2 outdated', self.output('stdout'))

    def test_interrupted_fetches_leave_nothing_running(self):
        names = ['a', 'b', 'c', 'd', 'e']
        self.make_repos(*names)
        self.slow_remotes(*names)
        for how in ('Ctrl+C', signal.SIGINT, signal.SIGTERM, 'SIGTERM, ignoring SIGINT'):
            with self.subTest(how=how):
                (self.root / 'fetches').unlink(missing_ok=True)
                ready = lambda: len(self.fetches()) == 4
                if how == 'Ctrl+C':
                    master, slave = pty.openpty()
                    process = self.start('git', 'repos', ('--check',), tty=slave, controlling=True)
                    os.close(slave)
                    self.until(ready)
                    os.write(master, b'\x03')
                    # A stand-in remote can miss Ctrl+C. The run then gives it 5 s.
                    self.until(lambda: self.output('status'), timeout=40)
                    self.assertEqual(self.output('status').strip(), '130')
                    os.close(master)
                    process.wait(timeout=5)
                else:
                    ignore = isinstance(how, str)
                    # Reading to the end shows that nothing holds the output open.
                    process = subprocess.Popen(
                        ['/bin/bash', str(self.script), '--no-config', '--no-self-update', '--only', 'repos',
                         '--check'], env=dict(self.env, PROBE_MODE='git'), stdin=subprocess.DEVNULL,
                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True,
                        preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_IGN if ignore else signal.SIG_DFL))
                    self.processes.append(process)
                    self.until(ready)
                    if ignore:
                        os.killpg(process.pid, signal.SIGINT)
                        time.sleep(.3)
                        self.assertIsNone(process.poll())
                    process.send_signal(signal.SIGTERM if ignore else how)
                    process.communicate(timeout=10)
                    self.assertEqual(process.returncode, 130 if how == signal.SIGINT else 143)
                self.assert_nothing_left()
                self.assertEqual(self.fetches('end'), [])

    def test_a_background_fetch_never_runs_a_custom_ssh_command(self):
        # It could ask on the terminal. Plain ssh is put in batch mode.
        names = ['a', 'b', 'c']
        self.make_repos(*names)
        for name in names:
            self.git('remote', 'set-url', 'origin', f'ssh://example.invalid/{name}', cwd=self.repo(name))
        (self.root / 'other').mkdir()
        for program in ('ssh', 'wrapper'):
            path = self.root / 'other' / program
            path.write_text('#!/bin/sh\ncase " $* " in *" -G "*) exit 1 ;; esac\necho "start $*" >>"$PROBE_DIR/ssh"\n'
                            '/bin/sleep .3\necho end >>"$PROBE_DIR/ssh"\nexit 255\n')
            path.chmod(0o755)
        (self.bin / 'ssh').symlink_to(self.root / 'other/ssh')
        for program, how in (('ssh', 'plain'), ('ssh', 'GIT_SSH_COMMAND'), ('wrapper', 'core.sshCommand'),
                             ('wrapper', 'GIT_SSH')):
            with self.subTest(program=program, how=how):
                (self.root / 'ssh').unlink(missing_ok=True)
                command = str(self.root / 'other' / program) + ('' if how == 'GIT_SSH' else ' -i key')
                env = dict(self.env)
                if how == 'core.sshCommand':
                    for name in names:
                        self.git('config', how, command, cwd=self.repo(name))
                else:
                    if how != 'plain':
                        self.env[how] = command
                self.assertEqual(self.run_updates('repos', '--check'), 1)
                self.env = env
                for name in names if how == 'core.sshCommand' else ():
                    self.git('config', '--unset', how, cwd=self.repo(name))
                log = [line.split() for line in self.output('ssh').splitlines()]
                calls = [line for line in log if line[0] == 'start']
                if how == 'plain':
                    # In the background, then again one at a time.
                    self.assertEqual(len(calls), 6)
                    self.assertEqual([call[1:3] for call in calls], [['-o', 'BatchMode=yes']] * 6)
                else:
                    self.assertEqual([line[0] for line in log], ['start', 'end'] * 3)

    def test_git_maintenance_ends_before_the_post_pull_script(self):
        self.make_repos('kept')
        repo, hooks = self.repo('kept'), self.root / 'hooks'
        hooks.mkdir()
        hook = hooks / 'pre-auto-gc'
        hook.write_text('#!/bin/sh\necho begin >>"$PROBE_DIR/order"\n/bin/sleep .5\necho end >>"$PROBE_DIR/order"\n')
        hook.chmod(0o755)
        for key, value in (('core.hooksPath', str(hooks)), ('gc.auto', '1'), ('maintenance.strategy', 'gc')):
            self.git('config', key, value, cwd=repo)
        # Git guesses how many loose objects there are from those in one directory.
        for number in (163, 453, 885):
            blob = self.root / 'blob'
            blob.write_text(f'x{number}')
            self.assertTrue(self.git('hash-object', '-w', str(blob), cwd=repo).startswith('17'))
        self.commit('kept')
        self.post_pull('kept', 'echo script >>"$PROBE_DIR/order"\n')
        self.assertEqual(self.run_updates('repos'), 0, self.output('stderr'))
        order = self.output('order').split()
        self.assertIn('begin', order, 'No maintenance ran')
        self.assertEqual(order[-1], 'script')
        self.assertEqual(order[:-1], ['begin', 'end'] * (len(order) // 2))
        # Git accepts these counts. They must not break the pull.
        for count in ('01', '08', ' 1', '+1'):
            self.env.update(GIT_CONFIG_COUNT=count, **{f'GIT_CONFIG_{part}_{number}': value for number in range(8)
                                                       for part, value in (('KEY', 'a.b'), ('VALUE', 'c'))})
            self.assertEqual(self.run_updates('repos'), 0, count + self.output('stderr'))

    def test_check_and_n_open_no_password_dialog(self):
        self.make_repos('web')
        self.git('update-server-info', cwd=self.root / 'web.git')
        password = 'Basic ' + base64.b64encode(b'user:good').decode()

        class Handler(http.server.SimpleHTTPRequestHandler):
            def do_GET(self):
                if self.headers.get('Authorization') == password:
                    return super().do_GET()
                self.send_response(401)
                self.send_header('WWW-Authenticate', 'Basic realm="test"')
                self.send_header('Content-Length', '0')
                self.end_headers()

            def log_message(self, *args):
                pass

        server = http.server.ThreadingHTTPServer(
            ('127.0.0.1', 0), functools.partial(Handler, directory=str(self.root)))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.git('remote', 'set-url', 'origin', f'http://127.0.0.1:{server.server_port}/web.git',
                 cwd=self.repo('web'))
        dialog = self.root / 'dialog'
        dialog.write_text('#!/bin/sh\necho "$1" >>"$PROBE_DIR/asked"\n'
                          'case "$1" in User*) echo user ;; *) echo good ;; esac\n')
        dialog.chmod(0o755)
        asked = self.root / 'asked'
        plain, config = dict(self.env, no_proxy='127.0.0.1'), self.root / 'gitconfig'
        for route in ('GIT_ASKPASS', 'SSH_ASKPASS', 'core.askPass'):
            self.env = dict(plain)
            if route == 'core.askPass':
                self.git('config', '--global', route, str(dialog))
            else:
                self.env[route] = str(dialog)
            for extra in (['--check'], ['-n']):
                with self.subTest(route=route, extra=extra):
                    self.assertEqual(self.run_updates('repos', *extra), 1)
                    self.assertFalse(asked.exists(), 'A password dialog opened')
                    self.assertIn('terminal prompts disabled',
                                  self.output('stdout') + self.output('stderr'))
            with self.subTest(route=route, extra='interactive'):
                self.assertEqual(self.run_updates('repos'), 0, self.output('stderr'))
                self.assertTrue(asked.exists(), 'An interactive run could not ask')
                asked.unlink()
        # Stored credentials work without a dialog.
        with config.open('a') as stream:
            stream.write('[credential]\n\thelper = "!f() { test $1 != get || '
                         'printf \'username=user\\\\npassword=good\\\\n\'; }; f"\n')
        for extra in (['--check'], ['-n']):
            with self.subTest(extra=extra, credentials='stored'):
                self.assertEqual(self.run_updates('repos', *extra), 0, self.output('stdout') + self.output('stderr'))
                self.assertFalse(asked.exists())


if __name__ == '__main__':
    unittest.main(verbosity=2)
