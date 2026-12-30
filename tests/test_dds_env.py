"""Shell DDS environment: dds_env.sh, dexec.sh and both images' bashrc lines."""
from pathlib import Path
import os
import re
import subprocess
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
DOCKER = ROOT / 'docker'
NS = {'d': 'http://www.eprosima.com/XMLSchemas/fastRTPS_Profiles'}


def resolve(script, **env):
    """Source script in a clean bash; return 'profile basename|range|domain'."""
    out = subprocess.run(
        ['bash', '-c', script + '\nprintf "%s|%s|%s" "${FASTRTPS_DEFAULT_PROFILES_FILE##*/}" '
         '"${ROS_AUTOMATIC_DISCOVERY_RANGE-unset}" "${ROS_DOMAIN_ID-unset}"'],
        env={'PATH': '/usr/bin:/bin', **env}, capture_output=True, text=True, check=True)
    return out.stdout


class DdsEnvTest(unittest.TestCase):
    SOURCE = f'source "{DOCKER / "dds_env.sh"}"'

    def setUp(self):
        self.me = subprocess.check_output(['id', '-un'], text=True).strip()
        self.other = 'nobody' if os.getuid() == 0 else 'root'

    def test_stack_user_gets_shared_memory_and_others_udp_only(self):
        stale = {'ROS_AUTOMATIC_DISCOVERY_RANGE': 'LOCALHOST',
                 'FASTRTPS_DEFAULT_PROFILES_FILE': '/etc/fastdds/profile.xml'}
        self.assertEqual(resolve(self.SOURCE, THORNBOTS_STACK_USER=self.me, **stale),
                         'fastdds_shell.xml|unset|unset')
        self.assertEqual(resolve(self.SOURCE, THORNBOTS_STACK_USER=self.other, **stale),
                         'fastdds_shell_udp.xml|unset|unset')

    def test_remote_dds_stays_opt_in(self):
        for value in ('true', '1'):
            self.assertEqual(resolve(self.SOURCE, THORNBOTS_REMOTE_DDS=value),
                             'profile.xml|unset|unset')
        for value in ('false', '', 'bogus'):
            self.assertIn('fastdds_shell', resolve(self.SOURCE, THORNBOTS_REMOTE_DDS=value))

    def test_profiles_are_loopback_only_and_reach_one_domain(self):
        for name, kinds in (('fastdds_shell.xml', ['UDPv4', 'SHM']),
                            ('fastdds_shell_udp.xml', ['UDPv4'])):
            root = ET.parse(DOCKER / name).getroot()
            self.assertEqual([e.text for e in root.iterfind('.//d:type', NS)], kinds)
            self.assertEqual({e.text for e in root.iterfind('.//d:address', NS) if e.text.strip()},
                             {'127.0.0.1'})
            # Every id a domain has ports for; id 120's port is the next domain's.
            self.assertEqual(root.find('.//d:maxInitialPeersRange', NS).text, '120')
            self.assertEqual(root.find('.//d:useBuiltinTransports', NS).text, 'false')

    def test_images_source_it_and_keep_the_container_domain(self):
        for name in ('Dockerfile.mac', 'Dockerfile.thornbots'):
            text = (DOCKER / name).read_text()
            self.assertIn('echo "source /etc/fastdds/dds_env.sh"', text)
            self.assertNotIn('LOCALHOST', text)
            echo = re.search(r'echo ["\']export ROS_DOMAIN_ID=.*?(?=; \\)', text).group(0)
            # The build's ROS_DOMAIN_ID argument is 1; the line it writes runs later.
            line = subprocess.check_output(['bash', '-c', echo], text=True,
                                           env={'PATH': '/usr/bin:/bin', 'ROS_DOMAIN_ID': '1'})
            self.assertTrue(resolve(line).endswith('|1'), name)
            self.assertTrue(resolve(line, ROS_DOMAIN_ID='7').endswith('|7'), name)

    def test_dexec_reasserts_the_domain_and_sources_it(self):
        source = (ROOT / 'scripts/dexec.sh').read_text()
        self.assertIn('export ROS_DOMAIN_ID=\\$_domain', source)
        self.assertIn('isaac_ros_common/docker/dds_env.sh', source)
        self.assertIn('[ -z \\"\\${THORNBOTS_REMOTE_DDS+x}\\" ] || { $DDS_ENV ; }', source)


if __name__ == '__main__':
    unittest.main()
