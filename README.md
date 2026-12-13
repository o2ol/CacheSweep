# CacheSweep

A single-purpose iOS app: **clear every app's `Library/Caches` and `tmp`**, powered by the
[hotd0g](https://github.com/lostfnm/hotd0g) sandbox escape.

No jailbreak. No daemon. Nothing else — no backups, no file browser, no system tweaks.

## What it does

- Connects to the Shortcuts daemon through the hotd0g escape and obtains a read-write
  sandbox extension for `/private/var/mobile/Containers/Data/Application`.
- Lists app data containers instantly (names come from a bundled catalog, sizes are computed
  lazily per row, so the list appears in a few seconds even with 350+ containers).
- Real app icons: fetched once per bundle id from Apple's public iTunes lookup and cached in
  the app's `Documents/Icons`. Sideloaded or enterprise apps that are not in the store fall
  back to a letter avatar.
- Deletes **only** the children of `Library/Caches` and `tmp` after an explicit confirmation.

## Safety

- Deletes only `<container>/Library/Caches/*` and `<container>/tmp/*`.
- Never touches `Documents`, `Library/Preferences`, databases, or any system setting.
- `com.apple.*` apps are unselected by default.
- Every deletion is confirmed in a dialog that shows the count and total size.
- Requires a signed install of your own; see *Building*.

## Requirements

- iPhone/iPad on iOS 16.0 – 27.3 RC.
- A developer certificate + provisioning profile that includes the device UDID.
- The app must be **trusted** in Settings → General → VPN & Device Management after install.

## Building

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project poc/CacheSweep.xcodeproj -scheme CacheSweep \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -archivePath build/CacheSweep.xcarchive archive \
  CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM=<YOUR_TEAM_ID>
```

Change `PRODUCT_BUNDLE_IDENTIFIER` in the project (currently `com.o2ol.cachesweep`) to an
App ID your profile covers. Then install the archived `.app` with Xcode, AltStore, Sideloadly,
or `devicectl device install app`.

`./build.sh` produces an unsigned IPA for re-signing tools.

## How it works

1. `siriactionsd` vends `com.apple.siri.VoiceShortcuts.xpc`, whose
   `resolveBookmarkData:completion:` lacks the `allowFileBookmarksAccess` check used by the
   sibling `resolveFilePath:workflowID:` method.
2. A real CloudDocs bookmark is used as a carrier; its `fp:` identifier (bookmark key
   `0x2070`) is rewritten to `PhotosFileProvider` with the item
   `../../../../Data/Application`, then resolved. The daemon returns an
   `FPSandboxingURLWrapper` holding a read-write sandbox extension.
3. The extension is consumed with `sandbox_extension_consume`, after which plain POSIX /
   `FileManager` calls work across every app data container.

`poc/CacheSweep/CacheSweepShim.{h,m}` contains only this chain: bookmark parsing/rebuilding,
the XPC round trip, and the traversal grant. Everything else was removed.

### Known limits

- `Library/Preferences` and the rest of `Library` are **not** reachable: the fid route is
  denied (`EPERM`), Photos/LocalStorage providers refuse to leave their roots, and
  `cfprefsd` writes are confined to the app's own container.
- Keychain, TCC-protected live data, and SMS are out of reach.
- `getattrlistbulk` returns nothing inside the sandbox, so sizes use ordinary enumeration.
- Icon lookup is the only network request the app makes; it sends bundle ids to
  `itunes.apple.com`. No account, no analytics.

## Layout

```
poc/CacheSweep.xcodeproj     Xcode project
poc/CacheSweep/
  ContentView.swift          UI + engine (SwiftUI, bottom tabs)
  CacheSweepShim.{h,m}       hotd0g chain, minimal
  Catalog/names.json         bundled bundle-id → display-name map
  Info.plist
build.sh                     unsigned IPA
```

## Credits

- **hotd0g** — Simon Münch ([lostfnm](https://github.com/lostfnm)), the escape itself.
- Facet / HDManager — prior open-source packaging of the same primitive; UI inspiration.

## License

GPL-3.0. See [LICENSE](LICENSE).
