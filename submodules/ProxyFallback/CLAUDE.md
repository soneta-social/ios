# ProxyFallback — agent notes

Soneta connects through a public MTProto proxy when Telegram cannot be reached directly (countries that block it), and
moves to another proxy when the one in use stops working. A port of Soneta for Android's `ProxyFallbackController`
(`soneta-social/android`, PR #24): same rules and timings, unless noted below.

## Pieces

- **`ProxyFallbackCore`** (Foundation only): the list's parsing and validation (`ProxyFallbackList`: `tg://proxy` and
  `t.me/proxy` links, IPv4 or host names, plain, `dd` and `ee` secrets with a UTF-8 domain), candidate order and the
  fastest-ping pick, and the strings (`ProxyFallbackStrings`: Russian and English literals chosen by the strings'
  `baseLanguageCode`, as the fork has no localization of its own). Host test: `ProxyFallbackCoreTests`.
- **`ProxyFallback`**: the controller (main queue), the switches it makes to the user's proxy settings
  (`ProxyFallbackSwitching`), the list store and the network path monitor. Created once, in the main app only, by
  `SharedAccountContextImpl`, watching the network the app shows (the primary account's, else the login's).
- **State that outlives a launch** is `ProxyFallbackSettings` (`TelegramUIPreferences`, shared data key 26): the switch,
  our proxy and whether we added it to the list, a proxy of ours the user moved away from (`orphan`), the last proxy
  that worked and the probe interval. **It is written in one account manager transaction with the `ProxySettings` it
  changes** (`updateProxyFallbackState`), and read through one `sharedData` signal of both keys, so the controller never
  sees our proxy switched on without our state saying so (which it would take as the user's choice).
- **TelegramCore** has one function for it, `probeDatacenterWithoutProxy` (`Sources/Network/ProxyServersStatuses.swift`):
  MtProtoKit's `pingProxy` with no proxy, a req_pq_multi on a connection of its own.
- **UI**: Settings ▸ Proxy has "Connect automatically" first, and our proxy's row reads "host:port · auto"
  (`ProxyListSettingsController`); the chat list hides the proxy's sponsor channel while ours is in use
  (`ChatListNodeState.hidesProxySponsor`, set by `ChatListNode` and chat list v2's `ChatListV2PageInteractionHost` from
  `automaticProxyIsInUse`); a toast with a Settings button says that Soneta connected through a proxy.

## Rules

- **Unreachable**: the watched network is "connecting" with no proxy on for 12 s, the app in the foreground and the
  user not having switched our proxy off this launch. **Dead**: "connecting" through our proxy for 15 s. In the
  background nothing is judged; the check comes back later.
- **Search**: candidates are the last good proxy, then the list, without those that failed in the last 30 min (forgotten
  on a network change). 16 are pinged at once through `ProxyServersStatuses`; the fastest answer wins, 1.5 s after the
  first one, or when all have answered, or after 15 s. All failed: start over in 60 s, list refreshed.
  **Android differs here**: its ping needs an auth key, so a fresh install switches proxies on one by one. MtProtoKit's
  ping is an unencrypted req_pq, so a login screen searches the same way as an account.
- **Switching**: our proxy goes to the top of the proxy list and replaces our previous one (and an orphan). A proxy the
  user saved keeps its place and stays theirs (it is never removed). If the user picks another proxy, ours is forgotten
  but left in the list until the next switch; if the user turns the proxy off, the fallback stops until the app
  restarts. Turning "Connect automatically" off also drops our proxy.
- **Going back to direct**: every 5 min while our proxy is in use and the probe interval has passed (30 min, doubling
  up to 24 h each time a direct connection fails right after a probe said it would work), and on a network change
  (at most once a minute), `probeDatacenterWithoutProxy` asks the datacenter. If it answers, our proxy is dropped.
- **The list**: downloaded at most hourly when needed, from this repo's `proxy-list` branch (raw.githubusercontent.com,
  then jsDelivr), then Soneta for Android's (same script, same list). Kept in `<basePath>/proxy-fallback/proxies.txt`
  (its mtime is the list's age); a first launch uses the copy bundled at the app's root
  (`Resources/soneta_proxies.txt`, via `Telegram/BUILD`'s Lib `data`). `.github/workflows/proxy-list.yml` refreshes the
  branch hourly with `scripts/proxy-list/collect.py` on GitHub's runner; the release build bundles the branch's copy
  (`release-build.yml`, "Bundle the current proxy list").
- **Never log a secret.** Log lines (`ProxyFallback` tag) name hosts only.

## Checking it

- Core: `./build-input/bazel-9.2.0-darwin-arm64 test //submodules/ProxyFallback:ProxyFallbackCoreTests`. If the test
  aborts with `Library not loaded: @rpath/libXCTestSwiftSupport.dylib`, `xcode-select` points at an Xcode that is gone;
  run the built binary with `DYLD_FALLBACK_LIBRARY_PATH` and `DYLD_FALLBACK_FRAMEWORK_PATH` set to Xcode's
  `Platforms/MacOSX.platform/Developer/{usr/lib,Library/Frameworks}` and `TEST_SRCDIR`/`TEST_WORKSPACE` for the
  bundled-list test.
- In the app (debug builds): launch with `TG_PROXY_FALLBACK_FORCE_SEARCH=1` (`SIMCTL_CHILD_…` for `simctl launch`) to
  search 5 s after launch as if Telegram were blocked; the toast and the "auto" row follow.
  `TG_PROXY_FALLBACK_PROBE_INTERVAL=<seconds>` probes that often, to watch the proxy being dropped again.
