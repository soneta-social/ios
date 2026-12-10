"""Development provisioning profiles for running Soneta on your own iPhone.

Bazel signs with ready profiles and cannot ask Apple for them. This builds an empty app once per bundle id of the app
and its extensions with Xcode's automatic signing, which creates the App IDs, the development
certificate and the profiles in the Apple account signed in to Xcode, then keeps each build's profile.

xcodebuild neither creates an iOS App Group nor assigns it. Once, at developer.apple.com/account/resources/identifiers:
register group.<bundle_id>, run this (it creates the App IDs and stops at the missing group), then select the group
under App Groups of each App ID and run it again.

    python3 build-system/Make/DevelopmentProfiles.py --configurationPath build-system/soneta-development-configuration.json \
        --device <udid from `xcrun devicectl list devices`>

The result is a --codesigningInformationPath for Make.py. It stays out of git: profiles name the devices.
See docs/releases.md.
"""

import argparse
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile

# The suffixes of the bundle ids in Telegram/BUILD; BuildConfiguration.copy_profiles_from_directory maps them.
SUFFIXES = ['', '.Share', '.NotificationContent', '.NotificationService', '.Widget', '.SiriIntents', '.BroadcastUpload']
XCODE_PROFILES = os.path.expanduser('~/Library/Developer/Xcode/UserData/Provisioning Profiles')
DEFAULT_OUTPUT = os.path.expanduser('~/.config/soneta/development-signing')


def entitlements(configuration, suffix):
    result = {'com.apple.security.application-groups': ['group.' + configuration['bundle_id']]}
    if suffix == '':
        result['aps-environment'] = 'development'
        if configuration['enable_siri']:
            result['com.apple.developer.siri'] = True
        if configuration['enable_icloud']:
            result['com.apple.developer.icloud-services'] = ['CloudKit', 'CloudDocuments']
            result['com.apple.developer.icloud-container-identifiers'] = ['iCloud.' + configuration['bundle_id']]
            result['com.apple.developer.ubiquity-kvstore-identifier'] = '$(TeamIdentifierPrefix)' + configuration['bundle_id']
    return result


def write_project(directory):
    """An app target with one source file, everything else given on xcodebuild's command line."""
    with open(directory + '/main.m', 'w') as file:
        file.write('int main(void) { return 0; }\n')
    objects = {
        'ROOT': {'isa': 'PBXProject', 'buildConfigurationList': 'PLIST', 'compatibilityVersion': 'Xcode 14.0',
                 'mainGroup': 'GROUP', 'targets': ['TARGET'], 'projectDirPath': '', 'projectRoot': ''},
        'GROUP': {'isa': 'PBXGroup', 'children': ['SOURCE', 'PRODUCT'], 'sourceTree': '<group>'},
        'SOURCE': {'isa': 'PBXFileReference', 'lastKnownFileType': 'sourcecode.c.objc', 'path': 'main.m', 'sourceTree': '<group>'},
        'PRODUCT': {'isa': 'PBXFileReference', 'explicitFileType': 'wrapper.application', 'path': 'Stub.app', 'sourceTree': 'BUILT_PRODUCTS_DIR'},
        'BUILDFILE': {'isa': 'PBXBuildFile', 'fileRef': 'SOURCE'},
        'SOURCES': {'isa': 'PBXSourcesBuildPhase', 'buildActionMask': '2147483647', 'files': ['BUILDFILE'], 'runOnlyForDeploymentPostprocessing': '0'},
        'TARGET': {'isa': 'PBXNativeTarget', 'name': 'Stub', 'productName': 'Stub', 'productType': 'com.apple.product-type.application',
                   'productReference': 'PRODUCT', 'buildConfigurationList': 'TLIST', 'buildPhases': ['SOURCES'], 'buildRules': [], 'dependencies': []},
        'PLIST': {'isa': 'XCConfigurationList', 'buildConfigurations': ['PCONFIG'], 'defaultConfigurationName': 'Debug'},
        'TLIST': {'isa': 'XCConfigurationList', 'buildConfigurations': ['TCONFIG'], 'defaultConfigurationName': 'Debug'},
        'PCONFIG': {'isa': 'XCBuildConfiguration', 'name': 'Debug', 'buildSettings': {'SDKROOT': 'iphoneos', 'IPHONEOS_DEPLOYMENT_TARGET': '16.0'}},
        'TCONFIG': {'isa': 'XCBuildConfiguration', 'name': 'Debug', 'buildSettings': {
            'PRODUCT_NAME': 'Stub', 'GENERATE_INFOPLIST_FILE': 'YES', 'CODE_SIGN_STYLE': 'Automatic',
            'TARGETED_DEVICE_FAMILY': '1,2', 'MARKETING_VERSION': '1.0', 'CURRENT_PROJECT_VERSION': '1'}},
    }
    # Xcode wants object ids of 24 hex digits.
    ids = {name: '{:024X}'.format(index + 1) for index, name in enumerate(objects)}

    def renamed(value):
        if isinstance(value, list):
            return [ids.get(item, item) for item in value]
        return ids.get(value, value) if isinstance(value, str) else value

    project = {'archiveVersion': '1', 'classes': {}, 'objectVersion': '56', 'rootObject': ids['ROOT'],
               'objects': {ids[name]: {key: renamed(value) for key, value in item.items()} for name, item in objects.items()}}
    os.makedirs(directory + '/Stub.xcodeproj')
    with open(directory + '/Stub.xcodeproj/project.pbxproj', 'wb') as file:
        plistlib.dump(project, file)


def make_profile(directory, configuration, suffix, device):
    bundle_id = configuration['bundle_id'] + suffix
    entitlements_path = directory + '/Stub.entitlements'
    with open(entitlements_path, 'wb') as file:
        plistlib.dump(entitlements(configuration, suffix), file)
    products = directory + '/products' + suffix
    result = subprocess.run([
        'xcodebuild', '-project', directory + '/Stub.xcodeproj', '-scheme', 'Stub', '-configuration', 'Debug',
        '-destination', 'id=' + device, '-derivedDataPath', directory + '/derived',
        '-allowProvisioningUpdates', '-allowProvisioningDeviceRegistration', 'build',
        'PRODUCT_BUNDLE_IDENTIFIER=' + bundle_id, 'DEVELOPMENT_TEAM=' + configuration['team_id'],
        'CODE_SIGN_ENTITLEMENTS=' + entitlements_path, 'CONFIGURATION_BUILD_DIR=' + products,
    ], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if result.returncode != 0:
        lines = [line for line in result.stdout.splitlines() if 'error' in line.lower()]
        raise RuntimeError('{}:\n{}'.format(bundle_id, '\n'.join(lines) or result.stdout[-2000:]))
    return products + '/Stub.app/embedded.mobileprovision'


def remove_cached_profile(configuration, suffix):
    """Deletes Xcode's downloaded copy of this bundle id's development profile; Xcode downloads it again."""
    identifier = '{}.{}{}'.format(configuration['team_id'], configuration['bundle_id'], suffix)
    for name in os.listdir(XCODE_PROFILES) if os.path.isdir(XCODE_PROFILES) else []:
        if not name.endswith('.mobileprovision'):
            continue
        path = XCODE_PROFILES + '/' + name
        decoded = subprocess.run(['security', 'cms', '-D', '-i', path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        if decoded.returncode != 0:
            continue
        profile = plistlib.loads(decoded.stdout)['Entitlements']
        if profile.get('application-identifier') == identifier and profile.get('get-task-allow'):
            os.remove(path)


def make_profile_with_group(directory, configuration, suffix, device, attempts=2):
    """Xcode keeps using a profile it downloaded before the App Group was assigned, so that copy is removed."""
    for attempt in range(attempts):
        try:
            return make_profile(directory, configuration, suffix, device)
        except RuntimeError as error:
            if 'application-groups' not in str(error) or attempt + 1 == attempts:
                raise
        remove_cached_profile(configuration, suffix)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--configurationPath', required=True)
    parser.add_argument('--device', required=True, help='UDID of the iPhone, connected and unlocked')
    parser.add_argument('--output', default=DEFAULT_OUTPUT)
    arguments = parser.parse_args()

    with open(arguments.configurationPath) as file:
        configuration = json.load(file)

    with tempfile.TemporaryDirectory() as directory:
        write_project(directory)
        profiles = {}
        failed = False
        for suffix in SUFFIXES:
            try:
                profiles[suffix] = make_profile_with_group(directory, configuration, suffix, arguments.device)
            except RuntimeError as error:
                print(error, flush=True)
                failed = True
                continue
            print('{}{}: ok'.format(configuration['bundle_id'], suffix), flush=True)

        if failed:
            sys.exit(1)

        # Only now, so a failed run keeps the previous profiles.
        os.makedirs(arguments.output + '/profiles', mode=0o700, exist_ok=True)
        os.makedirs(arguments.output + '/certs', mode=0o700, exist_ok=True)
        for suffix, path in profiles.items():
            shutil.copyfile(path, '{}/profiles/{}.mobileprovision'.format(arguments.output, suffix[1:] or 'App'))
    print('Profiles: {}/profiles'.format(arguments.output))


if __name__ == '__main__':
    main()
