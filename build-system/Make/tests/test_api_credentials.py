"""Tests for ApiCredentials.

Run: python3 -m unittest discover -s build-system/Make/tests -v
"""

import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))

import ApiCredentials  # noqa: E402

HASH = '0123456789abcdef' * 2
OTHER_HASH = 'fedcba9876543210' * 2


class ApiCredentialsTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = os.path.join(directory.name, 'telegram-api.json')

    def write(self, text):
        with open(self.path, 'w') as file:
            file.write(text)

    def test_neither_source(self):
        self.assertIsNone(ApiCredentials.load(environ={}, path=self.path))

    def test_unset_secrets_are_empty_strings(self):
        self.assertIsNone(ApiCredentials.load(environ={'TELEGRAM_API_ID': '', 'TELEGRAM_API_HASH': ''}, path=self.path))

    def test_file(self):
        for api_id in (123, '123'):
            self.write(json.dumps({'api_id': api_id, 'api_hash': HASH}))
            self.assertEqual(ApiCredentials.load(environ={}, path=self.path), ('123', HASH, self.path))

    def test_environment_wins_over_the_file(self):
        self.write(json.dumps({'api_id': 123, 'api_hash': HASH}))
        environ = {'TELEGRAM_API_ID': '456\n', 'TELEGRAM_API_HASH': OTHER_HASH}
        self.assertEqual(ApiCredentials.load(environ=environ, path=self.path), ('456', OTHER_HASH, 'the environment'))

    def test_half_a_pair_is_an_error(self):
        self.write(json.dumps({'api_id': 123, 'api_hash': HASH}))
        for environ in ({'TELEGRAM_API_ID': '456'}, {'TELEGRAM_API_HASH': OTHER_HASH}):
            with self.assertRaises(ValueError):
                ApiCredentials.load(environ=environ, path=self.path)

    def test_malformed_files(self):
        for text in ('{', '[]', '{}', json.dumps({'api_id': 'x', 'api_hash': HASH})):
            self.write(text)
            with self.assertRaises(ValueError, msg=text):
                ApiCredentials.load(environ={}, path=self.path)

    def test_errors_do_not_contain_the_hash(self):
        with self.assertRaises(ValueError) as context:
            ApiCredentials.load(environ={'TELEGRAM_API_ID': '1', 'TELEGRAM_API_HASH': HASH + 'ff'}, path=self.path)
        self.assertNotIn(HASH, str(context.exception))


if __name__ == '__main__':
    unittest.main()
