"""Exercise real lifecycle functions with inert Docker, lock and VM boundaries."""
import os
from pathlib import Path
import select
import shlex
import signal
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / 'scripts/agent_container.sh'
SOURCE = SCRIPT.read_text().split('sub="${1:-}";')[0]
MOCKS = r'''
OS=Linux
DEXEC="$STATE/dexec"
lock() { HELD=1; }
unlock() { HELD=0; }
colima_up() { :; }
colima_guard() { echo guard >> "$STATE/calls"; }
colima_stop_if_idle() { echo idle >> "$STATE/calls"; }
sleep() { :; }
docker() {
    echo "$*" >> "$STATE/calls"
    local name fmt token arg last="${!#}"
    case "$1" in
        inspect)
            name="$last"
            [ "$name" != isaac-agent-fixture ] || name="$(cat "$STATE/name" 2>/dev/null)"
            [ -n "$name" ] && [ -f "$STATE/$name" ] || return 1
            if [ "$MODE" = duplicate-signal ]; then kill -TERM $$; fi
            [ "${2:-}" = -f ] || return 0
            fmt="$3"
            case "$fmt" in
                *'.Id'*)
                    if [ "$MODE" = id-fail ] && [ ! -f "$STATE/id-failed" ]; then
                        touch "$STATE/id-failed"; return 1
                    fi
                    echo "$name" ;;
                *'thornbots.invocation'*) cat "$STATE/$name" ;;
                *'thornbots.agent'*) echo fixture ;;
                *'thornbots.domain'*) echo 100 ;;
                *'thornbots.partition'*) echo agent-fixture-100 ;;
                *'thornbots.src'*) echo "$WORKSPACE" ;;
                *) return 99 ;;
            esac ;;
        ps) return 0 ;;
        volume)
            case "$2" in
                inspect)
                    [ -f "$STATE/$last" ] || return 1
                    [ "${3:-}" != -f ] || cat "$STATE/$last" ;;
                create)
                    token=""
                    for arg in "$@"; do case "$arg" in thornbots.invocation=*) token="${arg#*=}" ;; esac; done
                    echo "$token" > "$STATE/$last"
                    if [ "$MODE" = volume-race ]; then echo other-invocation > "$STATE/$last"; fi
                    if [ "$MODE" = volume-fail ] && [ "$last" = isaac-agent-fixture-install ]; then return 1; fi
                    if [ "$MODE" = volume-signal ]; then kill -TERM $$; fi ;;
                rm) rm "$STATE/$last" ;;
                *) return 99 ;;
            esac ;;
        run)
            if [ "$2" = --rm ]; then
                case "$MODE" in plain-image) return 1 ;; probe-fail) return 125 ;; *) return 0 ;; esac
            fi
            token=""
            for arg in "$@"; do case "$arg" in thornbots.invocation=*) token="${arg#*=}" ;; esac; done
            echo owned-id > "$STATE/name"
            echo "$token" > "$STATE/owned-id"
            [ "$MODE" != run-fail ] ;;
        exec)
            if [ "$MODE" = ready-fail ]; then return 1; fi
            if [ "$MODE" = ready-signal ]; then kill -TERM $$; fi
            if [ "$MODE" = chown-fail ] && [ "$2" = -u ]; then return 1; fi ;;
        rm)
            rm "$STATE/$last"
            if [ "$(cat "$STATE/name")" = "$last" ]; then rm "$STATE/name"; fi ;;
        *) echo "unexpected Docker boundary: $*" >&2; return 99 ;;
    esac
}
'''


class AgentContainerTest(unittest.TestCase):
    def exercise(self, mode, command='run', existing=False, orphan=False, input_text=None, persistent=False, gpu="all", platform="Linux", flags=""):
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp)
            workspace = state / 'workspace'
            (workspace / 'isaac_ros_common').mkdir(parents=True)
            (state / 'dexec').write_text(
                '#!/bin/bash\n'
                'echo dexec >> "$STATE/calls"\n'
                'if [ "$MODE" = replacement ]; then\n'
                '  echo replacement-id > "$STATE/name"\n'
                '  echo other-invocation > "$STATE/replacement-id"\n'
                'fi\n'
                'if [ "$MODE" = command-signal ]; then kill -TERM "$PPID"; fi\n'
                'if [ "$MODE" = command-wait-signal ]; then kill -TERM "$PPID"; exec sleep 60; fi\n'
                'if [ "$MODE" = command-stdin ]; then cat > "$STATE/stdin"; fi\n'
                '[ "$MODE" != command-fail ] || exit 42\n')
            (state / 'dexec').chmod(0o755)
            if existing:
                (state / 'name').write_text('existing-id\n')
                (state / 'existing-id').write_text('old-invocation\n')
            if existing or orphan:
                (state / 'isaac-agent-fixture-build').write_text('old-invocation\n')
            invocation = f'cmd_{command} fixture -w {shlex.quote(str(workspace))} -i fake'
            invocation += flags
            if persistent:
                invocation += f' -p {shlex.quote(str(state / "artifacts"))} -n -z'
            if command == 'run':
                invocation += ' -- true'
            result = subprocess.run(
                ['/bin/bash', '-c', SOURCE + MOCKS + f'OS={platform}\n' + invocation],
                env=dict(os.environ, STATE=tmp, MODE=mode, WORKSPACE=str(workspace), ISAAC_AGENT_GPU=gpu),
                input=input_text, capture_output=True, text=True, timeout=10)
            files = {p.name: p.read_text() for p in state.iterdir() if p.is_file()}
            return result, files

    def test_mac_clean_execution_uses_root_home_and_user(self):
        result, files = self.exercise('normal', persistent=True, platform='Darwin')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('exec -i -u root --workdir', files['calls'])
        self.assertIn('env -i HOME=/root', files['calls'])

    def test_linux_image_without_robot_entrypoint_runs_as_root(self):
        for mode, user, home in (('normal', 'admin', '/home/admin'), ('plain-image', 'root', '/root')):
            with self.subTest(mode=mode):
                result, files = self.exercise(mode, persistent=True, gpu='none')
                self.assertEqual(result.returncode, 0, result.stderr)
                created = next(c for c in files['calls'].splitlines() if c.startswith('run --pull never'))
                self.assertEqual('--entrypoint' in created, user == 'admin')
                self.assertEqual('HOST_USER_UID' in created, user == 'admin')
                self.assertIn(f'chown {user}:{user} ', files['calls'])
                self.assertIn(f'exec -i -u {user} --workdir', files['calls'])
                self.assertIn(f'env -i HOME={home} ', files['calls'])

    def test_unreadable_image_fails_and_removes_owned_volumes(self):
        result, files = self.exercise('probe-fail', command='up')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('cannot inspect image', result.stderr)
        self.assertFalse(any(n.startswith('isaac-agent-') for n in files), files)

    def test_dds_and_foxglove_default_off_and_flags_turn_them_on(self):
        result, files = self.exercise('normal')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('-e THORNBOTS_REMOTE_DDS=false -e THORNBOTS_FOXGLOVE=false', files['calls'])
        result, files = self.exercise('normal', flags=' -F')
        self.assertIn('-e THORNBOTS_REMOTE_DDS=false -e THORNBOTS_FOXGLOVE=true', files['calls'])
        result, files = self.exercise('normal', flags=' -T')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('-T is only supported on Colima', result.stderr)

    def test_dexec_applies_the_remote_dds_switch_to_agent_containers_only(self):
        source = (SCRIPT.parent / 'dexec.sh').read_text()
        self.assertIn('${THORNBOTS_REMOTE_DDS:-false}', source)
        self.assertIn('unset FASTRTPS_DEFAULT_PROFILES_FILE; export ROS_AUTOMATIC_DISCOVERY_RANGE=LOCALHOST', source)
        gate = '[ -z \\"\\${THORNBOTS_ROS_DOMAIN_ID:-}\\" ] || case'
        self.assertIn(gate, source)

    def test_build_only_ci_can_disable_gpu_without_changing_robot_default(self):
        for gpu in ['all', 'none']:
            result, files = self.exercise('normal', gpu=gpu)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual('--gpus all' in files['calls'], gpu == 'all')
            self.assertEqual('NVIDIA_VISIBLE_DEVICES' in files['calls'], gpu == 'all')

    def test_persistent_offline_clean_execution_keeps_host_artifacts(self):
        result, files = self.exercise('normal', persistent=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = files['calls']
        self.assertIn('run --pull never --network none', calls)
        self.assertIn('/artifacts/build:/workspaces/isaac_ros-dev/build', calls)
        self.assertIn('/artifacts/install:/workspaces/isaac_ros-dev/install', calls)
        self.assertIn('/artifacts/log:/workspaces/isaac_ros-dev/log', calls)
        self.assertIn('env -i HOME=/home/admin', calls)
        self.assertIn('ROS_DOMAIN_ID=100 GZ_PARTITION=agent-fixture-100', calls)
        self.assertNotIn('volume create', calls)
        self.assertNotIn('volume rm', calls)
        self.assertIn('rm -f -v owned-id', calls)

    def test_duplicate_failure_and_signal_preserve_existing_resources(self):
        for mode in ['duplicate', 'duplicate-signal']:
            for command in ['run', 'up']:
                with self.subTest(mode=mode, command=command):
                    result, files = self.exercise(mode, command, existing=True)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(files['existing-id'], 'old-invocation\n')
                    self.assertEqual(files['isaac-agent-fixture-build'], 'old-invocation\n')
                    self.assertNotIn('rm -f', files['calls'])
                    self.assertNotIn('idle', files['calls'])

    def test_orphaned_volume_is_not_reused_or_deleted(self):
        result, files = self.exercise('normal', orphan=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(files['isaac-agent-fixture-build'], 'old-invocation\n')
        self.assertNotIn('volume create', files['calls'])

    def test_volume_created_by_a_racing_invocation_is_preserved(self):
        result, files = self.exercise('volume-race')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(files['isaac-agent-fixture-build'], 'other-invocation\n')
        self.assertNotIn('volume rm', files['calls'])

    def test_partial_startup_failures_and_signals_remove_only_owned_resources(self):
        for mode in ['volume-fail', 'volume-signal', 'run-fail', 'ready-fail',
                     'ready-signal', 'chown-fail', 'id-fail']:
            for command in ['run', 'up']:
                with self.subTest(mode=mode, command=command):
                    result, files = self.exercise(mode, command)
                    self.assertNotEqual(result.returncode, 0, result.stderr)
                    self.assertFalse(any(n.startswith('isaac-agent-') for n in files), files)
                    self.assertNotIn('owned-id', files)
                    self.assertNotIn('dexec\n', files['calls'])

    def test_normal_and_command_failure_cleanup_use_immutable_id(self):
        for mode, rc in [('normal', 0), ('command-fail', 42), ('command-signal', 143), ('command-wait-signal', 143), ('replacement', 0)]:
            with self.subTest(mode=mode):
                result, files = self.exercise(mode)
                self.assertEqual(result.returncode, rc, result.stderr)
                self.assertIn('rm -f -v owned-id\n', files['calls'])
                self.assertNotIn('owned-id', files)
                self.assertFalse(any(n.startswith('isaac-agent-') for n in files), files)
                if mode == 'replacement':
                    self.assertEqual(files['replacement-id'], 'other-invocation\n')

    def test_successful_up_retains_resources_for_explicit_down(self):
        result, files = self.exercise('normal', command='up')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('owned-id', files)
        self.assertNotIn('rm -f', files['calls'])

    def test_colima_stops_only_when_docker_reports_no_containers(self):
        cases = (('echo other-agent', False), ('return 1', False), ('return 0', True))
        for docker_ps, stops in cases:
            with self.subTest(docker_ps=docker_ps):
                mocks = (f'\nOS=Darwin\ndocker() {{ {docker_ps}; }}\n'
                         'colima() { echo "colima $1"; }\ncolima_stop_if_idle 2>&1\n')
                result = subprocess.run(['/bin/bash', '-c', SOURCE + mocks],
                                        capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual('colima stop' in result.stdout.splitlines(), stops,
                                 result.stdout)

    def test_clean_removes_old_stopped_containers_and_keeps_unreadable_running_ones(self):
        for status, removed in (('exited', True), ('dead', True), ('created', True),
                                ('running', False), ('paused', False),
                                ('restarting', False), ('', False)):
            with self.subTest(status=status):
                mocks = f'''
lock() {{ HELD=1; }}
unlock() {{ HELD=0; }}
colima_stop_if_idle() {{ :; }}
remove_task() {{ echo "removed $1"; }}
docker() {{
    case "$1 $*" in
        ps*) echo stale ;;
        *State.Status*) [ -n "{status}" ] && echo "{status}" ;;
        *thornbots.created*) echo 1 ;;
        inspect*) echo old ;;
        top*) echo "container is not running" >&2; return 1 ;;
        volume*) return 0 ;;
        *) return 99 ;;
    esac
}}
cmd_clean -t 1
'''
                result = subprocess.run(['/bin/bash', '-c', SOURCE + mocks],
                                        capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual('removed old' in result.stdout.splitlines(), removed,
                                 result.stdout + result.stderr)

    def test_interruptible_command_preserves_piped_input(self):
        payload = 'first command input\nsecond command input\n'
        result, files = self.exercise('command-stdin', input_text=payload)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(files['stdin'], payload)
        self.assertIn('rm -f -v owned-id\n', files['calls'])


class LockTest(unittest.TestCase):
    """The real lock functions against a private lock file."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.state = Path(directory.name)
        self.lock = self.state / 'lock'

    def shell(self, body):
        process = subprocess.Popen(
            ['/bin/bash', '-c', f'{SOURCE}\nLOCK={shlex.quote(str(self.lock))}\n{body}'],
            env=dict(os.environ, STATE=str(self.state)), stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            start_new_session=True)
        self.addCleanup(self.stop, process)
        return process

    def stop(self, process):
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):  # already gone (macOS: EPERM)
            pass
        process.communicate()

    def holder(self):
        process = self.shell('lock; echo held; read -r _; unlock; echo released; read -r _')
        self.assertEqual('held\n', self.readline(process))
        return process

    def readline(self, process, timeout=10):
        ready, _, _ = select.select([process.stdout], [], [], timeout)
        return process.stdout.readline() if ready else None

    def test_one_holder_at_a_time_after_a_dead_owner(self):
        first = self.holder()
        os.killpg(first.pid, signal.SIGKILL)
        first.wait()
        second = self.holder()
        third = self.shell('lock; echo held')
        self.assertIsNone(self.readline(third, 2))
        second.stdin.write('\n')
        second.stdin.flush()
        self.assertEqual('held\n', self.readline(third))

    def test_a_lock_file_nobody_holds_does_not_block(self):
        self.lock.write_text('')
        self.holder()

    def test_unlock_without_the_lock_leaves_the_owner_holding_it(self):
        self.holder()
        self.shell('unlock').wait(timeout=10)
        self.assertIsNone(self.readline(self.shell('lock; echo held'), 2))

    def test_daemons_left_by_colima_do_not_keep_the_lock(self):
        colima = self.state / 'colima'
        colima.write_text('#!/bin/sh\nsleep 60 >/dev/null 2>&1 &\n[ "$1" != status ]\n')
        colima.chmod(0o755)
        owner = self.shell('lock; PATH="$STATE:$PATH"; OS=Darwin\n'
                           'colima_up; colima_guard; unlock_status=$?; echo done')
        self.assertEqual('done\n', self.readline(owner))
        owner.wait(timeout=10)
        self.assertEqual('held\n', self.readline(self.shell('lock; echo held')))


if __name__ == '__main__':
    unittest.main()
