"""jetson_setup.sh leaves isaac-ros activate no host credential mounts on a robot."""
from pathlib import Path
import subprocess
import tempfile
import unittest

SETUP = Path(__file__).parents[1] / 'scripts/jetson_setup.sh'
ARGS = '/etc/isaac-ros-cli/.isaac_ros_dev-dockerargs'
# release-4.6's stock file.
STOCK = ''.join(f'-v `realpath ~/{name}`:/home/admin/{name}{mode}\n' for name, mode in (
    ('.ssh', ':ro'), ('.aws', ':ro'), ('.cache', ''), ('.config', ''),
    ('.gitconfig', ''), ('.bash_history', '')))


class RobotDockerArgs(unittest.TestCase):
    def setUp(self):
        self.source = SETUP.read_text()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.args = Path(tmp.name) / '.isaac_ros_dev-dockerargs'
        self.stock = Path(f'{self.args}.stock')

    def run_block(self):
        start = self.source.index(f'A={ARGS}\n')
        end = self.source.index('\nlog ', start)
        block = self.source[start:end].replace(ARGS, str(self.args))
        subprocess.run(['bash', '-euo', 'pipefail', '-c', block], check=True)

    def test_stock_mounts_are_emptied_and_kept_aside(self):
        self.args.write_text(STOCK)
        for _ in range(2):  # setup is safe to re-run
            self.run_block()
            self.assertEqual(self.args.read_text(), '')
            self.assertEqual(self.stock.read_text(), STOCK)

    def test_missing_file_becomes_empty(self):
        self.run_block()
        self.assertEqual(self.args.read_text(), '')
        self.assertFalse(self.stock.exists())

    def test_runs_after_the_package_that_ships_the_file(self):
        install = self.source.index('--force-confold isaac-ros-cli\n')
        self.assertLess(install, self.source.index(f'A={ARGS}\n'))

    def test_workspace_config_adds_no_docker_args(self):
        # setup_workspace.sh links scripts/ into the CLI's search path.
        self.assertFalse((SETUP.parent / '.isaac_ros_dev-dockerargs').exists())


if __name__ == '__main__':
    unittest.main()
