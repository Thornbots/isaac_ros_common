"""Interrupt the first-boot workspace clone, then retry it with real git."""

import os
import shutil
import subprocess
import unittest

import test_robot_firstboot


class FirstbootCloneTest(unittest.TestCase):
    def setUp(self):
        self.fixture = test_robot_firstboot.RobotFirstbootTest()
        self.fixture.setUp()
        self.addCleanup(self.fixture.doCleanups)
        f = self.fixture
        self.ws = f.home / 'workspaces/isaac_ros-dev'
        scripts = f.root / 'scripts-fixture'
        shutil.move(self.ws / 'src/isaac_ros_common', scripts)
        startup = f.root / 'startup-fixture'
        shutil.move(self.ws / 'src/isaac-ros-startup', startup)
        shutil.rmtree(self.ws)
        (f.bin / 'git').unlink()
        for command in ('git', 'rm', 'mv', 'rmdir', 'mkdir'):
            (f.bin / command).unlink(missing_ok=True)
            (f.bin / command).symlink_to(shutil.which(command))
        config = {'protocol.file.allow': 'always', 'user.name': 'test',
                  'user.email': 'test@example.invalid', 'commit.gpgsign': 'false',
                  'init.defaultBranch': 'main'}
        f.env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1',
                     GIT_CONFIG_COUNT=str(len(config)))
        for i, (key, value) in enumerate(config.items()):
            f.env[f'GIT_CONFIG_KEY_{i}'] = key
            f.env[f'GIT_CONFIG_VALUE_{i}'] = value

        self.common = self.repo('common', scripts, 'isaac_ros_common')
        self.startup = self.repo('startup', startup, 'isaac-ros-startup')
        self.super = f.root / 'super'
        self.git('init', '-q', str(self.super))
        for source, path in ((self.common, 'isaac_ros_common'),
                             (self.startup, 'isaac-ros-startup')):
            self.git('-C', str(self.super), 'submodule', '--quiet', 'add', str(source), path)
            self.git('-C', str(self.super), 'config', '-f', '.gitmodules',
                     f'submodule.{path}.branch', 'main')
        self.commit(self.super)
        with (f.state_dir / 'robot.env').open('a') as stream:
            stream.write(f'WS_REPO={self.super}\n')

    def git(self, *args):
        return subprocess.run(['git', *args], env=dict(self.fixture.env, PATH=os.environ['PATH']),
                              text=True, capture_output=True, check=True).stdout.strip()

    def repo(self, name, content, directory):
        path = self.fixture.root / name
        self.git('init', '-q', str(path))
        shutil.copytree(content, path, dirs_exist_ok=True)
        self.commit(path)
        return path

    def commit(self, path):
        self.git('-C', str(path), 'add', '-A')
        self.git('-C', str(path), 'commit', '-qm', 'fixture')

    def assert_fails_then_recovers(self, repair):
        result = self.fixture.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.fixture.marker.exists())
        self.assertFalse((self.ws / 'src').exists())
        repair()
        result = self.fixture.run_script()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(self.fixture.marker.exists())
        self.assertFalse((self.ws / 'src.partial').exists())
        for path in ('isaac_ros_common', 'isaac-ros-startup'):
            checkout = str(self.ws / 'src' / path)
            self.assertEqual(self.git('-C', checkout, 'symbolic-ref', '--short', 'HEAD'), 'main')
            self.assertEqual(self.git('-C', checkout, 'status', '--porcelain'), '')

    def move_away(self, path):
        hidden = path.with_name(path.name + '.offline')
        path.rename(hidden)
        return lambda: hidden.rename(path)

    def test_failed_clone_is_retried(self):
        self.assert_fails_then_recovers(self.move_away(self.super))

    def test_failed_submodule_fetch_is_retried(self):
        self.assert_fails_then_recovers(self.move_away(self.startup))

    def test_failed_branch_checkout_is_retried(self):
        def set_branch(name):
            self.git('-C', str(self.super), 'config', '-f', '.gitmodules',
                     'submodule.isaac-ros-startup.branch', name)
            self.commit(self.super)

        set_branch('absent')
        self.assert_fails_then_recovers(lambda: set_branch('main'))

    def test_finished_clone_keeps_local_edits(self):
        self.assertEqual(self.fixture.run_script().returncode, 0)
        edit = self.ws / 'src/isaac-ros-startup/install.sh'
        edit.write_text(edit.read_text() + '# local edit\n')
        self.fixture.marker.unlink()
        result = self.fixture.run_script()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('# local edit', edit.read_text())


if __name__ == '__main__':
    unittest.main()
