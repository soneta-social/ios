# Soneta releases on GitHub

## Versions

- **Version**: `versions.json` `"app"`, Soneta's own `MAJOR.MINOR.PATCH` (it started at 0.1.0 on 2026-12-10), not
  Telegram's. It becomes `CFBundleShortVersionString` of the app and its extensions. A release is the tag `vX.Y.Z`
  on `main`, and versions.json at that tag must say `X.Y.Z`.
- **Build number**: the commit count plus `build_number_offset` (`CFBundleVersion`), as Telegram's CI counted it, so
  every commit raises it, upstream merges included. Do not lower the offset: TestFlight refuses a build number that
  is not higher than the last one of the version.
- **Upstream merges**: Telegram raises `"app"` in versions.json too; a merge conflict there keeps Soneta's version.
  The release notes name the Telegram version the release is based on (versions.json at the merge base with
  `origin/upstream`).

`build-system/Make/ReleaseVersion.py` reads and raises the version and computes the build number; its tests are in
`build-system/Make/tests` (`python3 -m unittest discover -s build-system/Make/tests`).

## Making a release

Actions ▸ **Release** ▸ Run workflow, from `main`, choosing the part to raise: `patch`, `minor`, `major`, or `none`
to release the version versions.json already has (the first release, 0.1.0, was made so). The workflow
(`.github/workflows/release.yml`, on a GitHub-hosted Ubuntu runner) commits the new version to `main` as
"Soneta X.Y.Z", tags `vX.Y.Z` and pushes both at once, then calls the build (`release-build.yml`) for the tag.

The same build runs when someone with write access pushes a `v*` tag by hand (raise versions.json in a commit
first). A tag that the Release workflow pushes does not start it a second time: GITHUB_TOKEN pushes start no
workflows, so the Release workflow calls it itself.

The build checks the tag against versions.json, builds `release_arm64` and publishes the GitHub release
"Soneta X.Y.Z (build)" with `Soneta-X.Y.Z-<build>.ipa`, `Soneta-X.Y.Z-<build>-dSYMs.zip` and notes listing
Soneta's own commits since the previous tag (upstream's are left out).

Before building it bundles the current list of public proxies (the automatic proxy, `submodules/ProxyFallback`) from
the `proxy-list` branch, which `.github/workflows/proxy-list.yml` refreshes hourly; if the branch cannot be read, the
committed copy is bundled.

## Telegram API keys

Soneta has its own `api_id` and `api_hash` (my.telegram.org/apps). They are not in this public repository:
`build-system/appstore-configuration.json` keeps upstream's (`api_id` 8, Telegram's own), Soneta's configurations have
none, and
`build-system/Make/ApiCredentials.py` replaces them in every `Make.py` build and test run, from the first of:

1. `TELEGRAM_API_ID` and `TELEGRAM_API_HASH` in the environment. The release workflows set them from the repository
   secrets of the same names, and fail before tagging when one is missing.
2. `~/.config/soneta/telegram-api.json`, for local builds: `{"api_id": "…", "api_hash": "…"}`, mode 600.

With neither, the build uses the configuration file's pair and says so ("Telegram API keys: from …" in its output). The
secrets keep the keys out of git and the logs, not out of the app: an `api_hash` can be read from any shipped .ipa.

Changing a secret: `gh secret set TELEGRAM_API_HASH -R soneta-social/ios` (it asks for the value).

## What the .ipa is

The release is built with `build-system/soneta-release-configuration.json`: Soneta's bundle id (`social.soneta.ios`) and
team, iCloud and Siri off. Its profiles, `build-system/fake-codesigning/soneta`, are placeholders signed by the
self-signed certificate of `build-system/fake-codesigning`, not Apple's: a real development profile names the
developer's devices, and the .ipa is public. Make.py's `--adHocCodesigning` makes rules_apple sign ad hoc, so the
certificate need not be in any keychain. The .ipa installs on no device as it is: it is to be re-signed with the
user's own certificate and profiles. For a build on your own phone see "On your own iPhone" below, for TestFlight
"TestFlight" below.

rules_apple refuses an expired profile whatever its entitlements validation mode (plisttool's
`_sanity_check_profile`), and upstream's fake profiles expired on 2026-10-30. `build-system/Make/RefreshFakeProfiles.py`
moves their expiry date forward (to 2036-12-10 on 2026-12-10), signs them again with openssl and makes Soneta's from
them (`--soneta-only`: only those). If an upstream merge brings expired profiles back, run it again; also run it after
changing the bundle id or team in the release configuration.

## On your own iPhone

`build-system/soneta-development-configuration.json` has Soneta's bundle id (`social.soneta.ios`) and team, so the app
installs beside Telegram. iCloud and Siri are off in it. It has no API keys of its own (above).

1. The phone: connected, unlocked, Developer Mode on. Xcode ▸ Settings ▸ Accounts: signed in to the team.
2. The profiles, once a year and for every new phone: `build-system/Make/DevelopmentProfiles.py` (its header has the
   command and the App Group step at developer.apple.com). They go to `~/.config/soneta/development-signing`, outside
   git.
3. Build, then install the .app inside the .ipa:

```sh
python3 build-system/Make/Make.py --overrideXcodeVersion --cacheDir ~/telegram-bazel-cache build \
  --configurationPath build-system/soneta-development-configuration.json \
  --codesigningInformationPath ~/.config/soneta/development-signing \
  --buildNumber="$(python3 build-system/Make/ReleaseVersion.py build-number)" --configuration=release_arm64
stage="$(mktemp -d)" && unzip -q bazel-bin/Telegram/Telegram.ipa -d "$stage"
xcrun devicectl device install app --device <udid> "$stage/Payload/Telegram.app"
xcrun devicectl device process launch --device <udid> social.soneta.ios
```

## TestFlight

Soneta's App Store Connect record is `social.soneta.ios`, Apple ID 6846444051 (`appstore_id` in the release
configuration). Uploads are signed with an Apple Distribution certificate and App Store profiles, made through the App
Store Connect API with a team key (role App Manager):

1. The key, once: App Store Connect ▸ Users and Access ▸ Integrations ▸ App Store Connect API. Its file goes to
   `~/.config/soneta/AuthKey_<key id>.p8` and its ids to `~/.config/soneta/appstore-connect.json`
   (`{"key_id": "…", "issuer_id": "…", "key_path": "~/.config/soneta/AuthKey_<key id>.p8"}`), both mode 600.
2. The certificate and profiles, once a year: `build-system/Make/AppStoreSigning.py` (its header has the command). The
   certificate is created once; its private key stays in `~/.config/soneta/appstore-signing/certs` (a .p12 and its
   random password). It is installed in a keychain of its own, `~/.config/soneta/appstore-signing/signing.keychain-db`,
   which lets codesign use the key without asking: from the login keychain codesign waits for an "allow access"
   dialog, and the build's signing step fails after 15 minutes. That keychain locks at every restart: run
   `AppStoreSigning.py --configurationPath … --unlockKeychain` before building. The App IDs and their App Group come
   from "On your own iPhone".
3. Build and upload:

```sh
python3 build-system/Make/Make.py --overrideXcodeVersion --cacheDir ~/telegram-bazel-cache build \
  --configurationPath build-system/soneta-release-configuration.json \
  --codesigningInformationPath ~/.config/soneta/appstore-signing \
  --buildNumber="$(python3 build-system/Make/ReleaseVersion.py build-number)" --configuration=release_arm64
API_PRIVATE_KEYS_DIR=~/.config/soneta xcrun altool --upload-app -f bazel-bin/Telegram/Telegram.ipa -t ios \
  --apiKey <key id> --apiIssuer <issuer id>
```

TestFlight's tester groups are "Soneta Team" (internal, every build) and "Public Beta" (external, after Beta App Review).
The privacy policy that TestFlight and the store link to is `privacy.md` of
[soneta-social/soneta-social.github.io](https://github.com/soneta-social/soneta-social.github.io), served at
https://soneta-social.github.io/privacy/: change it there when the app starts handling data differently.

The app's privacy manifest, `Telegram/Telegram-iOS/PrivacyInfo.xcprivacy`, declares the required-reason APIs the code
calls; a new one (`developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api`) goes there.

## The runner

The build runs on a self-hosted GitHub Actions runner on the Mac that builds Soneta (Xcode, the bazel disk cache
`~/telegram-bazel-cache`), registered to `soneta-social/ios` with the labels `self-hosted, macOS, ARM64,
soneta-release` and run as a launchd service. Its workspace is a separate clone, so its first build fetches the
submodules and the Lean release and takes longer; later ones reuse them.

The repository is public. No workflow that runs on this runner may trigger on `pull_request` (or
`pull_request_target` with a checkout of the pull request), or a fork's code would run on that machine; the
repository requires approval before any outside contributor's workflow runs.

Setting it up (as the user the builds run as):

```sh
mkdir -p ~/actions-runner && cd ~/actions-runner
# Download the macOS arm64 runner from github.com/actions/runner/releases and check its sha256, then:
./config.sh --url https://github.com/soneta-social/ios \
  --token "$(gh api -X POST repos/soneta-social/ios/actions/runners/registration-token --jq .token)" \
  --name "$(hostname -s)-release" --labels soneta-release --work _work --unattended
./svc.sh install && ./svc.sh start
```

`./svc.sh stop` / `./svc.sh uninstall`, then `./config.sh remove --token …` (a removal token:
`gh api -X POST repos/soneta-social/ios/actions/runners/remove-token --jq .token`) takes it away again.
