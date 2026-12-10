"""Moves the expiration date of the fake-codesigning profiles forward and signs them again.

The profiles in build-system/fake-codesigning/profiles are signed by the self-signed certificate beside them
(certs/SelfSigned.p12, empty password), not by Apple. rules_apple's plisttool refuses any profile whose
ExpirationDate is in the past, whatever the entitlements validation mode, so a device build with them stops once
they expire. GenerateProfiles.py makes them from real profiles and keeps those dates; this script only moves the date
forward, keeping everything else in the profile, and needs no keychain: openssl signs.

Run: python3 build-system/Make/RefreshFakeProfiles.py [--years 10]
"""

import argparse
import datetime
import os
import plistlib
import subprocess
import sys
import tempfile

BASE_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'fake-codesigning')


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


def sign(plist_bytes, cert_pem, key_pem, destination):
    subprocess.run([
        'openssl', 'cms', '-sign', '-binary', '-nodetach', '-outform', 'DER',
        '-signer', cert_pem, '-inkey', key_pem, '-out', destination,
    ], input=plist_bytes, check=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--years', type=int, default=10)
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
        for name in names:
            path = os.path.join(profiles_path, name)
            profile = refreshed(decode_profile(path), now, arguments.years)
            sign(plistlib.dumps(profile), cert_pem, key_pem, path)
            if decode_profile(path)['ExpirationDate'] != profile['ExpirationDate']:
                print('{}: the signed profile does not read back'.format(name))
                sys.exit(1)
            print('{}: expires {}'.format(name, profile['ExpirationDate'].isoformat()))


if __name__ == '__main__':
    main()
