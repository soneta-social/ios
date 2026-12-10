"""Tests for ReleaseVersion.

Run: python3 -m unittest discover -s build-system/Make/tests -v
"""

import os
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))

import ReleaseVersion  # noqa: E402


class BumpTests(unittest.TestCase):
    def test_each_bump(self):
        self.assertEqual(ReleaseVersion.bumped('0.1.0', 'none'), '0.1.0')
        self.assertEqual(ReleaseVersion.bumped('0.1.9', 'patch'), '0.1.10')
        self.assertEqual(ReleaseVersion.bumped('0.1.9', 'minor'), '0.2.0')
        self.assertEqual(ReleaseVersion.bumped('0.9.9', 'major'), '1.0.0')

    def test_only_three_numbers_are_a_version(self):
        for version in ('13.5', '1.2.3.4', 'v1.2.3', '01.2.3', '1.2.3-beta', ''):
            with self.assertRaises(ValueError, msg=version):
                ReleaseVersion.bumped(version, 'patch')

    def test_unknown_bump(self):
        with self.assertRaises(ValueError):
            ReleaseVersion.bumped('0.1.0', 'micro')


class VersionsJsonTests(unittest.TestCase):
    TEXT = '{\n    "app": "0.1.0",\n    "xcode": "27.1",\n    "macos": "27"\n}\n'

    def test_only_the_app_value_changes(self):
        self.assertEqual(ReleaseVersion.with_version(self.TEXT, '0.2.0'), self.TEXT.replace('0.1.0', '0.2.0'))

    def test_a_missing_app_key_is_an_error(self):
        with self.assertRaises(ValueError):
            ReleaseVersion.with_version('{"xcode": "27.1"}', '0.2.0')


class GitTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.path = self.directory.name
        self.git('init', '-q', '-b', 'main')
        self.commit('13.5')

    def tearDown(self):
        self.directory.cleanup()

    def git(self, *arguments):
        subprocess.run(['git', '-C', self.path, '-c', 'user.name=t', '-c', 'user.email=t@t'] + list(arguments),
                       check=True, capture_output=True)

    def commit(self, version):
        with open(os.path.join(self.path, 'versions.json'), 'w') as file:
            file.write('{{\n    "app": "{}"\n}}\n'.format(version))
        with open(os.path.join(self.path, 'build_number_offset'), 'w') as file:
            file.write('100\n')
        self.git('add', '-A')
        self.git('commit', '-q', '--allow-empty', '-m', version)

    def test_build_number_is_commit_count_plus_offset(self):
        self.commit('0.1.0')
        self.assertEqual(ReleaseVersion.build_number(self.path), 102)

    def test_upstream_version_is_read_at_the_merge_base(self):
        self.git('branch', 'upstream')
        self.commit('0.1.0')
        self.assertEqual(ReleaseVersion.upstream_version(self.path, upstream='upstream'), '13.5')

    def test_no_upstream_branch(self):
        self.assertIsNone(ReleaseVersion.upstream_version(self.path, upstream='missing'))


if __name__ == '__main__':
    unittest.main()
