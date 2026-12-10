"""Soneta's release version and build number, for the GitHub release workflows (.github/workflows/release*.yml).

The version is versions.json "app", MAJOR.MINOR.PATCH, Soneta's own (not Telegram's); a release is tagged vX.Y.Z.
The build number is the commit count plus build_number_offset, as Telegram's CI counts it, so it grows with every
commit, upstream merges included.

  python3 build-system/Make/ReleaseVersion.py version          prints the version
  python3 build-system/Make/ReleaseVersion.py bump patch       writes the next version to versions.json, prints it
  python3 build-system/Make/ReleaseVersion.py build-number     prints the build number of HEAD
  python3 build-system/Make/ReleaseVersion.py upstream-version prints the Telegram version HEAD is based on

Tests: python3 -m unittest discover -s build-system/Make/tests
"""

import json
import os
import re
import subprocess
import sys

BASE_PATH = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))
VERSION_PATTERN = re.compile(r'^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$')
BUMPS = ('none', 'patch', 'minor', 'major')


def parse(version):
    match = VERSION_PATTERN.match(version)
    if match is None:
        raise ValueError('"{}" is not MAJOR.MINOR.PATCH'.format(version))
    return tuple(int(part) for part in match.groups())


def bumped(version, bump):
    major, minor, patch = parse(version)
    if bump == 'none':
        return version
    if bump == 'patch':
        return '{}.{}.{}'.format(major, minor, patch + 1)
    if bump == 'minor':
        return '{}.{}.0'.format(major, minor + 1)
    if bump == 'major':
        return '{}.0.0'.format(major + 1)
    raise ValueError('unknown bump "{}", expected one of {}'.format(bump, ', '.join(BUMPS)))


def with_version(versions_json_text, version):
    """versions.json's text with "app" replaced, every other byte kept (upstream merges touch this file)."""
    pattern = re.compile(r'("app"\s*:\s*)"[^"]*"')
    if len(pattern.findall(versions_json_text)) != 1:
        raise ValueError('versions.json must have exactly one "app" key')
    return pattern.sub(lambda match: '{}"{}"'.format(match.group(1), version), versions_json_text)


def read_version(base_path=BASE_PATH):
    with open(os.path.join(base_path, 'versions.json')) as file:
        version = json.load(file)['app']
    parse(version)
    return version


def git(*arguments, base_path=BASE_PATH):
    return subprocess.run(['git', '-C', base_path] + list(arguments), check=True, capture_output=True,
                          text=True).stdout.strip()


def build_number(base_path=BASE_PATH, revision='HEAD'):
    with open(os.path.join(base_path, 'build_number_offset')) as file:
        offset = int(file.read().strip())
    return int(git('rev-list', '--count', revision, base_path=base_path)) + offset


def upstream_version(base_path=BASE_PATH, revision='HEAD', upstream='origin/upstream'):
    """The Telegram version at the last upstream commit merged into revision, or None without that branch."""
    try:
        merge_base = git('merge-base', revision, upstream, base_path=base_path)
        text = git('show', '{}:versions.json'.format(merge_base), base_path=base_path)
    except subprocess.CalledProcessError:
        return None
    return json.loads(text)['app']


def main(arguments):
    if arguments == ['version']:
        print(read_version())
    elif len(arguments) == 2 and arguments[0] == 'bump':
        path = os.path.join(BASE_PATH, 'versions.json')
        with open(path) as file:
            text = file.read()
        version = bumped(read_version(), arguments[1])
        with open(path, 'w') as file:
            file.write(with_version(text, version))
        print(version)
    elif arguments == ['build-number']:
        print(build_number())
    elif arguments == ['upstream-version']:
        print(upstream_version() or 'unknown')
    else:
        print(__doc__)
        sys.exit(2)


if __name__ == '__main__':
    main(sys.argv[1:])
