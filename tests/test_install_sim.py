"""install-sim.sh must not let rosdep replace the image's librealsense."""

import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class InstallSimTest(unittest.TestCase):
    def skipped_keys(self, *, isaac):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'ws/src/roi_depth_query').mkdir(parents=True)
            if isaac:
                (root / 'share/isaac_ros_nitros_image_type').mkdir(parents=True)
            script = root / 'install-sim.sh'
            script.write_text((ROOT / 'docker/scripts/install-sim.sh').read_text()
                              .replace('/workspaces/isaac_ros-dev', str(root / 'ws'))
                              .replace('/opt/ros/jazzy/share', str(root / 'share')))
            (root / 'setup.bash').touch()
            (root / 'bin').mkdir()
            for name in ('apt-get', 'rosdep', 'rm', 'stat', 'sudo'):
                stub = root / 'bin' / name
                log = f'printf "%s\\n" "$@" >"{root}/rosdep.args"' if name == 'rosdep' else ':'
                stub.write_text(f'#!/bin/bash\n{log}\n')
                stub.chmod(0o755)
            env = dict(os.environ, ROS_SETUP=str(root / 'setup.bash'),
                       PATH=f'{root / "bin"}{os.pathsep}{os.environ["PATH"]}')
            result = subprocess.run(['bash', str(script)], env=env, text=True,
                                    capture_output=True, check=False)
            self.assertEqual(result.returncode, 0, result.stderr)
            args = (root / 'rosdep.args').read_text().splitlines()
            return args[args.index('--skip-keys') + 1].split()

    def test_isaac_image_skips_the_same_keys_as_its_dockerfile(self):
        dockerfile = (ROOT / 'docker/Dockerfile.thornbots').read_text()
        keys = re.search(r'--skip-keys "([^"]+)"', dockerfile).group(1).split()
        self.assertIn('librealsense2', keys)
        self.assertEqual(self.skipped_keys(isaac=True), keys)

    def test_image_without_isaac_keeps_the_stock_librealsense(self):
        self.assertNotIn('librealsense2', self.skipped_keys(isaac=False))


if __name__ == '__main__':
    unittest.main()
