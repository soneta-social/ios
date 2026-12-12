"""App Store signing for Soneta: the distribution certificate and the App Store profiles for TestFlight and the store.

It talks to the App Store Connect API with a team key (App Manager), so it needs no Xcode account and runs on any Mac:

    python3 build-system/Make/AppStoreSigning.py --configurationPath build-system/soneta-release-configuration.json

The key's ids are read from ~/.config/soneta/appstore-connect.json:

    {"key_id": "...", "issuer_id": "...", "key_path": "~/.config/soneta/AuthKey_<key_id>.p8"}

It creates an Apple Distribution certificate once (its private key never leaves this Mac: certs/distribution.p12 with
a random password in certs/distribution.password), then replaces the App Store profile of the app and of each extension.
The certificate goes into a keychain of its own, signing.keychain-db with a random password beside it, that lets
codesign use the key without asking: in the login keychain codesign waits for a dialog that a build cannot answer.
That keychain locks at every restart; `--unlockKeychain` unlocks it (and does nothing else) before a build. The App IDs and their App Group must already exist (DevelopmentProfiles.py).
The result, ~/.config/soneta/appstore-signing by default, is a --codesigningInformationPath for Make.py; it stays out
of git. See docs/releases.md.
"""

import argparse
import base64
import json
import os
import secrets
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.serialization import pkcs12
from cryptography.x509.oid import NameOID

# The suffixes of the bundle ids in Telegram/BUILD; BuildConfiguration.copy_profiles_from_directory maps them.
SUFFIXES = ['', '.Share', '.NotificationContent', '.NotificationService', '.Widget', '.SiriIntents', '.BroadcastUpload']
API = 'https://api.appstoreconnect.apple.com/v1'
DEFAULT_CREDENTIALS = os.path.expanduser('~/.config/soneta/appstore-connect.json')
DEFAULT_OUTPUT = os.path.expanduser('~/.config/soneta/appstore-signing')


class Api:
    def __init__(self, credentials_path):
        with open(credentials_path) as file:
            credentials = json.load(file)
        with open(os.path.expanduser(credentials['key_path'])) as file:
            self.private_key = file.read()
        self.key_id = credentials['key_id']
        self.issuer_id = credentials['issuer_id']

    def token(self):
        now = int(time.time())
        return jwt.encode(
            {'iss': self.issuer_id, 'iat': now, 'exp': now + 15 * 60, 'aud': 'appstoreconnect-v1'},
            self.private_key, algorithm='ES256', headers={'kid': self.key_id, 'typ': 'JWT'})

    def request(self, method, path, body=None, query=None):
        url = API + path
        if query:
            url += '?' + urllib.parse.urlencode(query)
        data = None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(url, data=data, method=method, headers={
            'Authorization': 'Bearer ' + self.token(), 'Content-Type': 'application/json'})
        try:
            with urllib.request.urlopen(request) as response:
                content = response.read()
        except urllib.error.HTTPError as error:
            details = error.read().decode(errors='replace')
            try:
                details = '; '.join(item.get('detail') or item.get('title', '') for item in json.loads(details)['errors'])
            except (ValueError, KeyError, TypeError):
                pass
            raise RuntimeError('{} {}: HTTP {}: {}'.format(method, path, error.code, details)) from None
        return json.loads(content) if content else None


def p12_bytes(private_key, certificate, password):
    # Triple DES and SHA-1: the PKCS#12 that `security import` reads on every macOS.
    encryption = (serialization.PrivateFormat.PKCS12.encryption_builder()
                  .kdf_rounds(50000)
                  .key_cert_algorithm(pkcs12.PBES.PBESv1SHA1And3KeyTripleDESCBC)
                  .hmac_hash(hashes.SHA1())
                  .build(password.encode()))
    return pkcs12.serialize_key_and_certificates(b'Soneta Distribution', private_key, certificate, None, encryption)


def security(*arguments):
    return subprocess.run(['security'] + list(arguments), check=True, capture_output=True, text=True).stdout


def write_private(path, content):
    with open(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), 'wb') as file:
        file.write(content)


def unlock_keychain(output):
    """Unlocks Soneta's signing keychain and keeps it in the search list, where codesign finds identities."""
    keychain = output + '/signing.keychain-db'
    with open(output + '/signing.keychain-password') as file:
        password = file.read().strip()
    security('unlock-keychain', '-p', password, keychain)
    search_list = [line.strip().strip('"') for line in security('list-keychains', '-d', 'user').splitlines()]
    if keychain not in search_list:
        security('list-keychains', '-d', 'user', '-s', *(search_list + [keychain]))
    return keychain, password


def install_certificate(output):
    """Puts the certificate into a new signing keychain, with codesign allowed to use its key without a dialog."""
    keychain = output + '/signing.keychain-db'
    if os.path.exists(keychain):
        security('delete-keychain', keychain)
    password = secrets.token_urlsafe(24)
    write_private(output + '/signing.keychain-password', password.encode())
    security('create-keychain', '-p', password, keychain)
    security('set-keychain-settings', keychain)  # no timeout, no lock on sleep
    keychain, password = unlock_keychain(output)
    with open(output + '/certs/distribution.password') as file:
        p12_password = file.read().strip()
    security('import', output + '/certs/distribution.p12', '-k', keychain, '-P', p12_password,
             '-T', '/usr/bin/codesign', '-T', '/usr/bin/security')
    security('set-key-partition-list', '-S', 'apple-tool:,apple:,codesign:', '-s', '-k', password, keychain)


def existing_certificate(api, certs):
    """The certificate made by an earlier run, if Apple still has it and it has not expired."""
    id_path = certs + '/distribution.id'
    if not all(os.path.exists(certs + '/distribution.' + name) for name in ('id', 'p12', 'password')):
        return None
    with open(id_path) as file:
        certificate_id = file.read().strip()
    try:
        result = api.request('GET', '/certificates/' + certificate_id)
    except RuntimeError as error:
        if 'HTTP 404' in str(error):
            return None
        raise
    expiration = result['data']['attributes'].get('expirationDate', '')
    if expiration and expiration < time.strftime('%Y-%m-%dT%H:%M:%S', time.gmtime(time.time() + 7 * 24 * 3600)):
        return None
    return certificate_id


def make_certificate(api, certs):
    private_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    csr = (x509.CertificateSigningRequestBuilder()
           .subject_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, 'Soneta Distribution')]))
           .sign(private_key, hashes.SHA256()))
    result = api.request('POST', '/certificates', {'data': {'type': 'certificates', 'attributes': {
        'certificateType': 'DISTRIBUTION',
        'csrContent': base64.b64encode(csr.public_bytes(serialization.Encoding.DER)).decode()}}})
    certificate = x509.load_der_x509_certificate(base64.b64decode(result['data']['attributes']['certificateContent']))
    password = secrets.token_urlsafe(24)

    os.makedirs(certs, mode=0o700, exist_ok=True)
    for name, content in (('p12', p12_bytes(private_key, certificate, password)), ('password', password.encode()),
                          ('id', result['data']['id'].encode())):
        write_private('{}/distribution.{}'.format(certs, name), content)
    return result['data']['id']


def bundle_id_resource(api, identifier):
    result = api.request('GET', '/bundleIds', query={'filter[identifier]': identifier, 'limit': '200'})
    for item in result['data']:
        if item['attributes']['identifier'] == identifier:
            return item['id']
    raise RuntimeError('{}: no App ID; create it with DevelopmentProfiles.py first'.format(identifier))


def make_profile(api, identifier, certificate_id):
    resource = bundle_id_resource(api, identifier)
    name = 'Soneta App Store ' + identifier
    # Profile names are unique per team: drop the previous one of this bundle id.
    previous = api.request('GET', '/profiles', query={'filter[name]': name, 'limit': '200'})
    for item in previous['data']:
        if item['attributes']['name'] == name:
            api.request('DELETE', '/profiles/' + item['id'])
    result = api.request('POST', '/profiles', {'data': {
        'type': 'profiles',
        'attributes': {'name': name, 'profileType': 'IOS_APP_STORE'},
        'relationships': {
            'bundleId': {'data': {'type': 'bundleIds', 'id': resource}},
            'certificates': {'data': [{'type': 'certificates', 'id': certificate_id}]}}}})
    return base64.b64decode(result['data']['attributes']['profileContent'])


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--configurationPath', required=True)
    parser.add_argument('--credentials', default=DEFAULT_CREDENTIALS)
    parser.add_argument('--output', default=DEFAULT_OUTPUT)
    parser.add_argument('--unlockKeychain', action='store_true', help='only unlock the signing keychain')
    arguments = parser.parse_args()

    if arguments.unlockKeychain:
        unlock_keychain(arguments.output)
        print('Signing keychain: unlocked')
        return

    with open(arguments.configurationPath) as file:
        configuration = json.load(file)
    api = Api(arguments.credentials)
    certs = arguments.output + '/certs'

    certificate_id = existing_certificate(api, certs)
    if certificate_id is None:
        certificate_id = make_certificate(api, certs)
        install_certificate(arguments.output)
        print('Distribution certificate: created, in {}/signing.keychain-db'.format(arguments.output), flush=True)
    elif not os.path.exists(arguments.output + '/signing.keychain-db'):
        install_certificate(arguments.output)
        print('Distribution certificate: kept, now in {}/signing.keychain-db'.format(arguments.output), flush=True)
    else:
        unlock_keychain(arguments.output)
        print('Distribution certificate: kept', flush=True)

    with tempfile.TemporaryDirectory() as directory:
        failed = False
        for suffix in SUFFIXES:
            identifier = configuration['bundle_id'] + suffix
            try:
                content = make_profile(api, identifier, certificate_id)
            except RuntimeError as error:
                print(error, flush=True)
                failed = True
                continue
            with open('{}/{}.mobileprovision'.format(directory, suffix[1:] or 'App'), 'wb') as file:
                file.write(content)
            print('{}: ok'.format(identifier), flush=True)
        if failed:
            sys.exit(1)

        # Only now, so a failed run keeps the previous profiles.
        profiles = arguments.output + '/profiles'
        shutil.rmtree(profiles, ignore_errors=True)
        shutil.copytree(directory, profiles)
        os.chmod(profiles, 0o700)
    print('Profiles: {}'.format(profiles))


if __name__ == '__main__':
    main()
