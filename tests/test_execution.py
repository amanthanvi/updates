#!/usr/bin/env python3
"""Subprocess regressions using isolated, marker-controlled command stubs."""
import fcntl
import io
import json
import os
from pathlib import Path
import pty
import select
import signal
import subprocess
import sys
import tempfile
import termios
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
        if mode == 'terminated':
            os.kill(os.getpid(), 15)
        if mode == 'pty':
            print('Type confirmation:', flush=True)
            (root / 'ready').touch()
            if input() != 'confirmed':
                sys.exit(7)
            (root / 'answered').touch()
        elif mode in ('nested', 'nested-stubborn', 'cleans-up'):
            # Ctrl+C can arrive as soon as start_worker says it is ready.
            try:
                start_worker(stubborn=mode == 'nested-stubborn')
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
            elif mode == 'terminated':
                os.kill(os.getpid(), 15)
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
        self.launching = False
        self.stop_now = None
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
            return Path(f'/proc/{pid}/stat').read_text(errors='replace').rpartition(')')[2].split()[0] != 'Z'
        except OSError:
            return Path('/proc/self').exists() is False

    @staticmethod
    def children(process):
        if Path('/proc/self/stat').exists():
            # A small Linux system may have no ps.
            found = []
            for path in Path('/proc').glob('[0-9]*/stat'):
                try:
                    if path.read_text(errors='replace').rpartition(')')[2].split()[1] == str(process.pid):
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

    def until_ready(self):
        # How soon a stub starts depends on how busy the machine is, and is not
        # what any test here checks. This only ends a test that hangs. Limits on
        # what updates does after that belong to the tests, and stay short.
        self.until(lambda: (self.root / 'ready').exists(), timeout=60)

    def output(self, name):
        path = self.root / name
        return path.read_text() if path.exists() else ''

    def launch(self, command, **options):
        """Start a command in a session of its own, for tearDown to stop."""
        self.launching = True
        try:
            process = subprocess.Popen(command, start_new_session=True, **options)
            self.processes.append(process)
        finally:
            self.launching = False
        if self.stop_now:
            self.stop_now()
        return process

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
        return self.launch(command, env=env, stdin=tty if tty is not None else subprocess.DEVNULL,
                           stdout=streams['stdout'], stderr=streams['stderr'],
                           preexec_fn=control if tty is not None and controlling else None)

    def test_parent_signals_stop_active_commands(self):
        for mode, module in (('brew', 'brew'), ('ncu', 'node'),
                             ('preflight', 'node'), ('pip', 'python'),
                             ('pip-version', 'python'), ('pip-help', 'python')):
            for sig, status in ((signal.SIGINT, 130), (signal.SIGTERM, 143)):
                with self.subTest(mode=mode, signal=sig):
                    for name in ('ready', 'release', 'child.pid', 'calls', 'timer.pids'):
                        (self.root / name).unlink(missing_ok=True)
                    process = self.start(mode, module)
                    self.until_ready()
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
            self.until_ready()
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
        self.until_ready()
        pid = int((self.root / 'child.pid').read_text())
        # The fixture owns this newly created session and its process group.
        os.killpg(process.pid, signal.SIGINT)
        self.assertEqual(process.wait(timeout=5), 130)
        self.until(lambda: not self.alive(pid))
        self.until(lambda: not any(self.alive(timer) for timer in self.timer_pids()))
        self.assertNotIn('"ncu"', self.output('calls'))

    def test_log_file_keeps_the_end_of_a_cancelled_run(self):
        log = self.root / 'cancelled.log'
        for sig, status in ((signal.SIGINT, 130), (signal.SIGTERM, 143)):
            for extra in ((), ('--json',)):
                with self.subTest(signal=sig, extra=extra):
                    for name in ('ready', 'cancelled.log'):
                        (self.root / name).unlink(missing_ok=True)
                    # For npm, the output of a whole function is redirected.
                    process = self.start('npm', 'node', ('--log-file', str(log)) + extra)
                    self.until(lambda: (self.root / 'ready').exists())
                    pauses = len(self.timer_pids())
                    os.killpg(process.pid, sig)
                    self.assertEqual(process.wait(timeout=5), status)
                    self.assertIn('ERROR: Interrupted', self.output('cancelled.log'))
                    self.assertLess(len(self.timer_pids()) - pauses, 20, 'Waited for tee until the limit')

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
            self.until_ready()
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
        process = self.launch(
            ['/bin/bash', str(self.script), '--no-config', '--no-self-update', '--only', 'brew'],
            env=dict(self.env, PROBE_MODE='brew'), stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_IGN))
        self.until_ready()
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
                self.until_ready()
                process.send_signal(signal.SIGTERM)
                self.assertEqual(process.wait(timeout=10), 143)
                self.until(lambda: not self.alive(int(self.output('child.pid'))), timeout=1)
                self.assertFalse((self.root / 'worker.finished').exists())

    def test_sigterm_reaches_a_tool_whose_name_the_kernel_cut_short(self):
        # Linux keeps 15 bytes of a name, here with half of the last character.
        tool = self.root / 'aaaaaaaaaaaaaa\u00e9'
        tool.write_text('#!/bin/sh\necho $$ >"$PROBE_DIR/child.pid"\ntouch "$PROBE_DIR/ready"\n/bin/sleep 15\n')
        tool.chmod(0o755)
        brew = self.bin / 'brew'
        brew.unlink()
        brew.write_text('#!/bin/sh\nexec "$PROBE_DIR/' + tool.name + '"\n')
        brew.chmod(0o755)
        self.env['LC_ALL'] = 'C.UTF-8'
        process = self.start('cut-name', 'brew')
        self.until(lambda: (self.root / 'ready').exists())
        process.send_signal(signal.SIGTERM)
        self.assertEqual(process.wait(timeout=5), 143)
        self.assertFalse(self.alive(int(self.output('child.pid'))))

    def test_sigterm_waits_for_a_tool_it_cannot_signal(self):
        # For a command that sudo started, every kill fails.
        self.script.write_text('#!/bin/bash\nkill() {\n\tcase " $* " in\n'
                               '\t*" $(cat "$PROBE_DIR/child.pid" 2>/dev/null) "*) return 1 ;;\n\tesac\n'
                               '\tbuiltin kill "$@"\n}\n' + self.script.read_text())
        process = self.start('brew', 'brew')
        self.until(lambda: (self.root / 'ready').exists())
        process.send_signal(signal.SIGTERM)
        with self.assertRaises(subprocess.TimeoutExpired):
            process.wait(timeout=1)
        (self.root / 'release').touch()
        self.assertEqual(process.wait(timeout=5), 143)

    def test_child_interrupt_status_stops_later_modules(self):
        process = self.start('brew130', 'brew,node')
        self.assertEqual(process.wait(timeout=5), 130)
        self.assertNotIn('"ncu"', self.output('calls'))
        self.assertNotIn('"upgrade"', self.output('calls'))

    def test_a_terminated_tool_fails_only_its_own_module(self):
        process = self.start('terminated', 'brew,python')
        self.assertEqual(process.wait(timeout=5), 1)
        self.assertIn('==> SUMMARY ok=0 skip=0 fail=2 ', self.output('stdout'))

    def test_brew_no_ask_is_scoped_to_noninteractive_mode(self):
        for extra, expected in (((), '<unset>'), (('-n',), '1')):
            with self.subTest(extra=extra):
                for name in ('ready', 'release'):
                    (self.root / name).unlink(missing_ok=True)
                process = self.start('brew', 'brew', extra)
                self.until_ready()
                self.assertEqual(self.output('brew-no-ask'), expected)
                (self.root / 'release').touch()
                self.assertEqual(process.wait(timeout=5), 0)

    def test_heartbeat_is_live_and_quiet_mode_has_no_helper(self):
        process = self.start('brew', 'brew')
        self.until_ready()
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
        self.until_ready()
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

    def override_builtins(self, code):
        path = self.root / 'overrides'
        path.write_text(code)
        self.env['BASH_ENV'] = str(path)

    def test_a_lost_stop_line_does_not_stall_the_run(self):
        # When the helper's timer fires just as the line that stops it arrives,
        # Bash can take the line and still report a timeout.
        self.override_builtins('read() {\n'
                               '  builtin read "$@" || return\n'
                               '  case "$*" in *-u*8*) echo >>"$PROBE_DIR/lost"; return 142 ;; esac\n'
                               '}\n')
        self.env['UPDATES_PROGRESS_INTERVAL'] = '1'
        process = self.start('brew', 'brew')
        self.until(lambda: (self.root / 'ready').exists())
        (self.root / 'release').touch()
        self.assertEqual(process.wait(timeout=10), 0, self.output('stdout') + self.output('stderr'))
        self.assertNotEqual(self.output('lost'), '', 'No stop line was lost')

    def test_an_unread_stop_line_does_not_silence_later_commands(self):
        # The first helper's timer fires after its command was collected and
        # before the stop line is written, so that line stays in the pipe.
        self.override_builtins('read() {\n'
                               '  if [[ "$*" == *-u*8* && ! -e "$PROBE_DIR/unread" ]]; then\n'
                               '    : >"$PROBE_DIR/unread"\n'
                               '    while kill -0 "$child" 2>/dev/null; do /bin/sleep .02; done\n'
                               '    return 142\n'
                               '  fi\n'
                               '  builtin read "$@"\n'
                               '}\n')
        self.env['UPDATES_PROGRESS_INTERVAL'] = '1'
        process = self.start('npm-fail', 'node')
        self.until(lambda: (self.root / 'ready').exists())
        self.assertTrue((self.root / 'unread').exists(), 'No stop line was left unread')
        self.until(lambda: 'still running (' in self.output('stdout'))
        (self.root / 'release').touch()
        self.assertEqual(process.wait(timeout=5), 1)

    def test_progress_continues_for_a_command_of_another_user(self):
        # kill -0 fails for a command that sudo runs as root.
        self.override_builtins('kill() {\n'
                               '  [ "$1" != -0 ] || [ "$2" = "$$" ] || { echo >>"$PROBE_DIR/refused"; return 1; }\n'
                               '  builtin kill "$@"\n'
                               '}\n')
        self.env['UPDATES_PROGRESS_INTERVAL'] = '1'
        process = self.start('brew', 'brew')
        self.until(lambda: self.output('stdout').count('still running (') >= 3, timeout=10)
        self.assertNotEqual(self.output('refused'), '', 'Nothing checked the command')
        (self.root / 'release').touch()
        self.assertEqual(process.wait(timeout=5), 0)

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
        self.until_ready()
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
        self.until_ready()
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
                process = self.launch(
                    ['/bin/bash', str(self.script), '--no-config', '--no-self-update', '--only', 'claude',
                     '--log-file', str(self.root / (name + '.log'))] + list(extra),
                    env=dict(self.env, PROBE_MODE='log-file'), stdin=subprocess.DEVNULL,
                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
                # Reads until every process holding the output pipe closes it.
                process.communicate(timeout=10)
                self.assertEqual(process.returncode, 0)
                marker = self.root / 'descendant.pid'
                descendant = int(marker.read_text())
                self.assertTrue(self.alive(descendant), 'The background process ended too early')
                os.kill(descendant, signal.SIGTERM)
                marker.unlink()

    def test_a_deleted_temporary_directory_does_not_stall_the_run(self):
        npm = self.bin / 'npm'
        npm.unlink()
        npm.write_text('#!/bin/sh\n[ "$1" = install ] || exit 0\n'
                       'case "$*" in *--dry-run*) exit 0 ;; esac\n'
                       'echo "first words" >&2\n'
                       'while [ ! -e "$PROBE_DIR/release" ]; do /bin/sleep 0.02; done\n'
                       'rm -rf "$TMPDIR"/*\necho "last words" >&2\n')
        npm.chmod(0o755)
        process = self.start('deleted-tmp', 'node')
        self.until(lambda: 'first words' in self.output('stderr'))
        (self.root / 'release').touch()
        self.assertEqual(process.wait(timeout=5), 0, self.output('stderr'))
        self.assertIn('last words', self.output('stderr'))

    def test_parallel_pip_reuses_finished_worker_before_first_completes(self):
        process = self.start('pip-scheduler', 'python', ('--parallel', '2'))
        self.until_ready()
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
                self.until_ready()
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


def main(args):
    """Serve tests/run_cases.py, or run as an ordinary unittest script."""
    if args == ['--list']:
        print('\n'.join(unittest.defaultTestLoader.getTestCaseNames(ExecutionTests)))
        return 0
    if args[:1] == ['--case'] and len(args) == 3:
        name, done_file = args[1:]
        test = ExecutionTests(name)

        def stop(number=None, frame=None):
            if number and getattr(test, 'launching', False):
                # tearDown does not know the new process yet.
                test.stop_now = stop
                return
            # The commands under test have sessions of their own, and a stub
            # that waits for its test would otherwise wait forever.
            try:
                test.tearDown()
            finally:
                os._exit(1)

        signal.signal(signal.SIGTERM, stop)
        report = io.StringIO()
        result = unittest.TextTestRunner(stream=report, verbosity=0).run(test)
        if not result.wasSuccessful() or result.skipped or result.testsRun != 1:
            print(report.getvalue())
            return 1
        Path(done_file).write_text(name)
        return 0
    unittest.main(verbosity=2)


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
