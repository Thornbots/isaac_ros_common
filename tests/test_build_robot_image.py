"""Exercise the shipping registry's lifetime in build_robot_image.sh."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / 'scripts' / 'build_robot_image.sh'


class BuildRobotImageShipTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        base = Path(directory.name).resolve()
        scripts = base / 'workspace/src/isaac_ros_common/scripts'
        scripts.mkdir(parents=True)
        self.script = scripts / SCRIPT.name
        shutil.copy2(SCRIPT, self.script)
        (scripts / 'setup_workspace.sh').write_text('#!/bin/bash\n')
        # The CLI's python prints the image tag, and builds when BUILD is set.
        python = base / 'cli/venv/bin/python'
        python.parent.mkdir(parents=True)
        python.write_text('#!/bin/bash\n[ -n "${BUILD:-}" ] || echo repo:image_abc\n')
        binaries = base / 'bin'
        binaries.mkdir()
        docker = binaries / 'docker'
        docker.write_text('#!/bin/bash\n'
                          'echo "$*" >> "$DOCKER_LOG"\n'
                          'case "$1" in\n'
                          'info) echo aarch64 ;;\n'
                          'ps) echo "${REGISTRY_ID:-}" ;;\n'
                          'push) exit "${PUSH_RC:-0}" ;;\n'
                          'esac\n')
        ssh = binaries / 'ssh'
        ssh.write_text('#!/bin/bash\nexit "${SSH_RC:-0}"\n')
        for tool in (python, docker, ssh):
            tool.chmod(0o755)
        self.log = base / 'docker.log'
        self.env = dict(os.environ, PATH=f'{binaries}:{os.environ["PATH"]}',
                        DOCKER_LOG=str(self.log), DOCKER_HOST='unix:///fixture',
                        ISAAC_ROS_CLI_PREFIX=str(base / 'cli'))
        for name in ('DRY_RUN', 'SEED_FROM', 'BUILD', 'DOCKER_DEFAULT_PLATFORM'):
            self.env.pop(name, None)

    def ship(self, returncode=0, **env):
        self.log.write_text('')
        result = subprocess.run(['bash', str(self.script), 'robot'],
                                env=dict(self.env, **env), text=True,
                                capture_output=True, timeout=20)
        self.assertEqual(result.returncode, returncode, result.stderr)
        return self.log.read_text().splitlines()

    def test_registry_started_by_this_run_is_stopped(self):
        calls = self.ship()
        self.assertEqual(calls[-1], 'stop thornbots-registry')

    def test_registry_is_stopped_when_shipping_fails(self):
        for env in ({'PUSH_RC': '7'}, {'SSH_RC': '7'}):
            with self.subTest(env=env):
                calls = self.ship(returncode=7, **env)
                self.assertEqual(calls[-1], 'stop thornbots-registry')

    def test_running_registry_is_left_alone(self):
        calls = self.ship(REGISTRY_ID='abc123')
        self.assertFalse([c for c in calls if c.startswith(('stop', 'rm ', 'run'))])


if __name__ == '__main__':
    unittest.main()
