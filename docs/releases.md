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

## What the .ipa is

Until Soneta has its own team id, bundle ids and profiles, the release is built with
`build-system/fake-codesigning`: Telegram's bundle ids (`ph.telegra.Telegraph`) and profiles signed by the
self-signed certificate beside them. Make.py's `--adHocCodesigning` makes rules_apple sign ad hoc, so the
certificate need not be in any keychain. The .ipa installs on no device as it is: it is to be re-signed with the
user's own certificate and profiles. TestFlight follows once the fork's own signing exists.

rules_apple refuses an expired profile whatever its entitlements validation mode (plisttool's
`_sanity_check_profile`), and upstream's fake profiles expired on 2026-10-30. `build-system/Make/RefreshFakeProfiles.py`
moves their expiry date forward (to 2036-12-10 on 2026-12-10) and signs them again with openssl. If an upstream merge
brings expired profiles back, run it again.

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
