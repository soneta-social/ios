"""Moves the expiration date of the fake-codesigning profiles forward and signs them again, and makes Soneta's from them.

The profiles in build-system/fake-codesigning/profiles are signed by the self-signed certificate beside them
(certs/SelfSigned.p12, empty password), not by Apple. rules_apple's plisttool refuses any profile whose
ExpirationDate is in the past, whatever the entitlements validation mode, so a device build with them stops once
they expire. GenerateProfiles.py makes them from real profiles and keeps those dates; this script only moves the date
forward, keeping everything else in the profile, and needs no keychain: openssl signs.

fake-codesigning/soneta/profiles has the same profiles for the bundle id and team of soneta-release-configuration.json,
made anew from the refreshed ones with only the entitlements that configuration asks for. Releases are built with them.

Run: python3 build-system/Make/RefreshFakeProfiles.py [--years 10]
"""

import argparse
import datetime
import json
import os
import plistlib
import subprocess
import sys
import tempfile
import uuid

BASE_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'fake-codesigning')
SONETA_CONFIGURATION = os.path.join(BASE_PATH, '..', 'soneta-release-configuration.json')
# The app and the extensions a release embeds; the watch app is not one of them.
SONETA_PROFILES = ['Telegram', 'Share', 'NotificationContent', 'NotificationService', 'Widget', 'Intents', 'BroadcastUpload']


def decode_profile(path):
    data = subprocess.run(['security', 'cms', '-D', '-i', path], check=True, capture_output=True).stdout
    return plistlib.loads(data)


def refreshed(profile, now, years):
    result = dict(profile)
    result.pop('DER-Encoded-Profile', None)
    result['CreationDate'] = now
    result['ExpirationDate'] = now.replace(year=now.year + years)
    result['TimeToLive'] = (result['ExpirationDate'] - now).days
    return result


def for_soneta(profile, configuration):
    """The profile for Soneta's bundle id and team, with the entitlements its App IDs have and no others."""
    source = profile['Entitlements']
    suffix = source['application-identifier'].split('.ph.telegra.Telegraph', 1)[1]
    bundle_id, team_id = configuration['bundle_id'], configuration['team_id']
    entitlements = {
        'application-identifier': '{}.{}{}'.format(team_id, bundle_id, suffix),
        'com.apple.developer.team-identifier': team_id,
        'com.apple.security.application-groups': ['group.' + bundle_id],
        'get-task-allow': False,
        'keychain-access-groups': [team_id + '.*'],
    }
    if 'aps-environment' in source:
        entitlements['aps-environment'] = source['aps-environment']
    result = dict(profile)
    result['Entitlements'] = entitlements
    result['ApplicationIdentifierPrefix'] = [team_id]
    result['TeamIdentifier'] = [team_id]
    result['TeamName'] = 'Soneta'
    result['AppIDName'] = 'Soneta'
    result['Name'] = 'Soneta placeholder {}{}'.format(bundle_id, suffix)
    result['UUID'] = str(uuid.uuid5(uuid.NAMESPACE_DNS, entitlements['application-identifier']))
    return result


def sign(plist_bytes, cert_pem, key_pem, destination):
    subprocess.run([
        'openssl', 'cms', '-sign', '-binary', '-nodetach', '-outform', 'DER',
        '-signer', cert_pem, '-inkey', key_pem, '-out', destination,
    ], input=plist_bytes, check=True)


def write(profile, cert_pem, key_pem, path):
    sign(plistlib.dumps(profile), cert_pem, key_pem, path)
    if decode_profile(path) != profile:
        print('{}: the signed profile does not read back'.format(path))
        sys.exit(1)
    print('{}: {} expires {}'.format(os.path.relpath(path, BASE_PATH), profile['Entitlements']['application-identifier'],
                                     profile['ExpirationDate'].isoformat()))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--years', type=int, default=10)
    parser.add_argument('--soneta-only', action='store_true', help="leave Telegram's profiles as they are")
    arguments = parser.parse_args()

    p12_path = os.path.join(BASE_PATH, 'certs', 'SelfSigned.p12')
    profiles_path = os.path.join(BASE_PATH, 'profiles')
    now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0, tzinfo=None)

    with tempfile.TemporaryDirectory() as temp_dir:
        cert_pem = os.path.join(temp_dir, 'cert.pem')
        key_pem = os.path.join(temp_dir, 'key.pem')
        subprocess.run(['openssl', 'pkcs12', '-in', p12_path, '-passin', 'pass:', '-legacy', '-nokeys', '-out',
                        cert_pem], check=True)
        subprocess.run(['openssl', 'pkcs12', '-in', p12_path, '-passin', 'pass:', '-legacy', '-nocerts', '-nodes',
                        '-out', key_pem], check=True)

        names = sorted(name for name in os.listdir(profiles_path) if name.endswith('.mobileprovision'))
        profiles = {name: refreshed(decode_profile(os.path.join(profiles_path, name)), now, arguments.years) for name in names}
        if not arguments.soneta_only:
            for name, profile in profiles.items():
                write(profile, cert_pem, key_pem, os.path.join(profiles_path, name))

        with open(SONETA_CONFIGURATION) as file:
            configuration = json.load(file)
        soneta_path = os.path.join(BASE_PATH, 'soneta', 'profiles')
        os.makedirs(soneta_path, exist_ok=True)
        for name in SONETA_PROFILES:
            name += '.mobileprovision'
            write(for_soneta(profiles[name], configuration), cert_pem, key_pem, os.path.join(soneta_path, name))


if __name__ == '__main__':
    main()
