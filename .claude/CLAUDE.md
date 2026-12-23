# Soneta for iOS

Soneta is a fork of Telegram for iOS. This file holds what every task needs. The rest is in:

- **`PROJECT_GUIDE.md`**: Telegram's own guide, kept under this name so that their updates still merge into it. List its sections with `grep -nE '^#{2,3} ' PROJECT_GUIDE.md`, then read only the section you need. Its machine details (signing repository, simulators K1–K3) are Telegram's: use the commands below.
- **A `CLAUDE.md` beside a subsystem's code.** It loads when you read a file in that directory. Read it first when you plan a change from elsewhere. Find one with `git ls-files '*CLAUDE.md' | grep -i <name>`.
- **`AGENTS.md`**: how to check a visual change from recorded frames.

A section name in quotes without a file, here or as "root `CLAUDE.md`, X" in another document, is a section of `PROJECT_GUIDE.md`.

New notes go beside the subsystem's code. Rules that every Soneta task needs go here; keep this file under 12 KB. Don't add to `PROJECT_GUIDE.md`.

## This fork

- `scripts/sync-upstream.sh` brings in Telegram's updates. After a sync, read what changed in `PROJECT_GUIDE.md` and correct this file if a rule here changed.
- Bazel targets, modules and files keep Telegram's names. UI text says Soneta only where it means the app itself; Telegram stays for the network, the account and its services.
- The repository is public. Never commit API keys, signing files or device ids. `api_id` / `api_hash` come from the environment or `~/.config/soneta/telegram-api.json`.
- Release or upload to TestFlight only when the user asks. Steps, versions and builds for a phone: `docs/releases.md`. The version is `"app"` in `versions.json`.
- No workflow on the self-hosted runner may trigger on pull requests.
- Every external download in the build carries a checksum ("CI builds and external downloads").

## Build and test

There is no build of a single module. Simulator build:

```sh
python3 build-system/Make/Make.py --overrideXcodeVersion --cacheDir ~/telegram-bazel-cache build \
  --configurationPath build-system/appstore-configuration.json \
  --codesigningInformationPath build-system/fake-codesigning --buildNumber=1 --configuration=debug_sim_arm64
```

- Add `--continueOnError` after `build` when many files may have errors.
- One test target: the same command with `test` instead of `build`, without `--buildNumber` and `--configuration`, plus `--target //<package>:<Tests>`. All tests take about 80 minutes, so name targets. The lists, host tests and test pitfalls are in "Build".
- A change to state sync or the Lean core (`Sources/State/`, `TelegramCore/SyncCore/`, `Tests/StateSync/`, `third-party/lean-runtime/`) runs `test --suite sync`, about 30 minutes.
- Verify with the debug build and tests. Don't build release only to look for compiler crashes: CI does.
- A failed iOS test that hangs: `pgrep -fl "simctl diagnose"`; killing that process is safe.

## Simulator

- Use the booted simulator (`xcrun simctl list devices booted`). The build above has the bundle id `ph.telegra.Telegraph`; phone and release builds have `social.soneta.ios`.
- `simctl install` does not replace an installed app with the same build number. Copy the whole `.app` from `bazel-bin/Telegram/Telegram.ipa` over the installed one, which keeps the login. Follow the script in "Updating the running simulator after a rebuild": it checks the new app exists before it deletes the old one. Never install from `Telegram_archive-root/`, which goes stale.
- Drive the UI with the `mcp__XcodeBuildMCP__*` tools, or `axe` for taps at a point. Without either, say so and ask the user to do the interactive check. Don't use `cliclick`, `osascript` or `screencapture`.
- Before timing or gesture checks, restart a simulator that has run for hours, after making sure nobody is using it.

## UI rules

- **Check every visual change from recorded frames**, not from a green build: `AGENTS.md`.
- **Never animate a text view's size.** Set new bounds at once and animate only the position, from an anchor at the aligned edge. Don't put such a text in `VStack` or `HStack`. Code: `AGENTS.md`, "Animated text".
- **A view never sets its own `frame`.** The parent does; the view lays out its children in `self.bounds`.
- **List rows read neighbors only through `ListViewItemNeighbors`.** A descriptor must hold everything a neighbor reads, or the row goes stale on screen. Never pass items instead. Details: "Neighbor descriptors".
- **iPhone Duo:** read `reservedCorners`, never hardcode the island's size. Portrait can have a side inset. A fix must reduce to the old expression on other phones. `docs/iphone-duo-layout.md`.
- **Keyboard and touches:** never call `remoteKeyboardWindowForScreen:create:` (it crashes); get the keyboard's window with `internalGetKeyboardForScene:`, where nil means there is no keyboard. No app window can stand above the keyboard; put content into the keyboard's window. A layer that draws nothing gets no touches. "iOS 26/27 windows and touch delivery".

## Code rules

- **Only TelegramCore may `import TelegramApi`.** TelegramCore never imports UIKit or Display.
- **Postbox is being removed from other modules.** Before touching such imports, read "Postbox → TelegramEngine refactor". Never typealias `Postbox`, `Account` or `MediaBox`; add no wrapper structs unless the wave's spec allows them; never replace its protocols with `Any`; change no behaviour. The build fails if a file imports Postbox or uses `.postbox` without being in `submodules/Postbox/AllowedImporters.txt` or `AllowedPostboxAccess.txt`. A change that removes the last use also removes the line.
- **A false logout is the worst outcome there is.** Read `submodules/MTProtoRustEngine/CLAUDE.md` before touching logout, permanent keys or authorization.
- **Nothing in state sync gives up on an error**, logout aside.
- **ICU:** only functions in the SDK's `unicode/*.h` are allowed; App Store review rejects others (`unumf_*`, `udat_*`, …). Format through Foundation.
- **Swift 6.4 miscompiles** a local closure with `[weak x]` that also captures a `var` and is only called directly. Use `[self]` there.
- **Pixel loops** are about 300 times slower in modules built without `-O`, which is almost all of them in debug. Read "Per-module `-O` and pixel loops" first.
- A new extension, app library or framework goes into the export lists (`Telegram/CLAUDE.md`), or the release link fails. Nothing looks up the app's own symbols by name.
- Never hand-edit `Telegram/WatchApp/` (a synced snapshot).
- Style: Swift conventions, sorted imports, explicit types where they help, no sensitive data in errors or logs, comments on public API.

## Where things are

App and extensions: `Telegram/`. Libraries: `submodules/`. External code: `third-party/`. Below, `UI/` means `submodules/TelegramUI/Components/` and `Core/` means `submodules/TelegramCore/`.

| Area | Guide |
| :- | :- |
| News: feeds, Bubbles | `UI/News/CLAUDE.md` |
| Automatic proxy | `submodules/ProxyFallback/CLAUDE.md` |
| Read Later, Profile Wall | code in `UI/ReadLater`, `UI/ProfileWall` |
| Chat history list, sending | `submodules/TelegramUI/Sources/CLAUDE.md`, `UI/CoreList/CLAUDE.md` |
| Chat list | `UI/ChatList/ChatListV2Screen/CLAUDE.md` |
| Profile and settings | `UI/PeerInfo/ProfileScreen/CLAUDE.md` |
| Composer and rich text | `docs/richtext-composer.md`, `UI/RichTextEditor/CLAUDE.md`, `docs/instantpage-richtext.md` |
| Media grid and photo picker | `UI/MediaGrid/CLAUDE.md`, `submodules/MediaPickerUI/CLAUDE.md` |
| Opening chats, state sync | `Core/Sources/State/CLAUDE.md`, `docs/state-sync.md` |
| Telegram API schema | `submodules/TelegramApi/CLAUDE.md` |
| Database | `submodules/Postbox/CLAUDE.md` |
| Calls and broadcasts | `submodules/TelegramCallsUI/CLAUDE.md`, `submodules/TelegramVoip/CLAUDE.md`, `submodules/TgVoipWebrtc/CLAUDE.md` |
| Audio session | `submodules/TelegramAudio/CLAUDE.md` |
| Speech: dictation, transcription | `UI/Chat/ChatInputDictationEngine/CLAUDE.md` |
| Message widgets | `UI/MessageWidget/CLAUDE.md` |
| CI, compiler crashes | `build-system/Make/CLAUDE.md` |
| Everything else | `PROJECT_GUIDE.md`, "Subsystem guides" |
