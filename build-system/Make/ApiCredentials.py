"""Soneta's own Telegram api_id and api_hash, kept out of this public repository.

The tracked build configuration still carries Telegram's (api_id 8). A build takes its own pair from the environment
(TELEGRAM_API_ID and TELEGRAM_API_HASH, as the release workflow does from the repository's secrets) or else from
~/.config/soneta/telegram-api.json: {"api_id": "…", "api_hash": "…"}. With neither it keeps the configuration's pair.
See docs/releases.md.
"""

import json
import os
import re

ID_VARIABLE = 'TELEGRAM_API_ID'
HASH_VARIABLE = 'TELEGRAM_API_HASH'
DEFAULT_PATH = os.path.expanduser('~/.config/soneta/telegram-api.json')


def checked(api_id, api_hash, source):
    """The pair as strings. The messages never contain the values: they end up in build logs."""
    api_id = str(api_id or '').strip()
    api_hash = str(api_hash or '').strip()
    if not re.fullmatch(r'[1-9][0-9]*', api_id):
        raise ValueError('{}: api_id is missing or not a number'.format(source))
    if not re.fullmatch(r'[0-9a-f]{32}', api_hash):
        raise ValueError('{}: api_hash is missing or not 32 lowercase hex digits'.format(source))
    return api_id, api_hash


def load(environ=None, path=DEFAULT_PATH):
    """(api_id, api_hash, source), or None when neither the environment nor the file has them."""
    environ = os.environ if environ is None else environ
    # Half a pair is an error, not a reason to fall back: the build would silently use other keys.
    if environ.get(ID_VARIABLE) or environ.get(HASH_VARIABLE):
        source = 'the environment'
        return checked(environ.get(ID_VARIABLE), environ.get(HASH_VARIABLE), source) + (source,)
    if os.path.exists(path):
        with open(path) as file:
            try:
                values = json.load(file)
            except json.JSONDecodeError as error:
                raise ValueError('{}: not valid JSON (line {})'.format(path, error.lineno)) from None
        if not isinstance(values, dict):
            raise ValueError('{}: not a JSON object'.format(path))
        return checked(values.get('api_id'), values.get('api_hash'), path) + (path,)
    return None
