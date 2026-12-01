# iOS development and agent testing

This project uses MobileBuildMCP (the current name of XcodeBuildMCP) for simulator builds, screenshots, accessibility snapshots, taps, logs, and tests. InjectionNext is the selected hot reload engine; Inject refreshes SwiftUI views. InjectionIII and HotSwiftUI are alternatives and are not installed for this project.

## Setup on a new Mac

1. Install Xcode, select it with `xcode-select`, and install an iOS simulator runtime compatible with the project's iOS 18.0 deployment target. Open `dressed.xcodeproj` in Xcode once to resolve packages.
2. Install MobileBuildMCP using the [official installation instructions](https://github.com/getsentry/MobileBuildMCP). Check `mobilebuildmcp --version`; the tracked `.codex/config.toml` resolves the executable from your `PATH`.
3. Download the current signed [InjectionNext release](https://github.com/johnno1962/InjectionNext/releases) to `/Applications/InjectionNext.app`. This machine uses 2.0.1. The app and Swift package should be the same release. Run `xcodebuild -resolvePackageDependencies -project dressed.xcodeproj -scheme dressed`.
4. For optional InjectionNext agent tools, enable its local control server with `defaults write com.johnholdsworth.InjectionNext mcpServer -bool true`, restart the app, copy `/Applications/InjectionNext.app/Contents/Resources/mcp-server` to a writable local directory, and run `npm ci` there. Register the copied `index.js` with your own Node executable in your user-level Codex configuration. Do not commit a machine-specific path to the project configuration. The control socket is local at `/tmp/InjectionNext-control.sock`.
5. Trust this repository in Codex and start a new Codex session from the repository root so its project `.codex/config.toml` loads. `codex mcp get MobileBuildMCP` confirms registration. Optional InjectionNext registration needs a separate check on each machine.
6. Create an iPhone 17 Pro simulator with the newest runtime installed in Xcode. This Mac has a `Dressed iPhone 17 Pro iOS 27` device on iOS 27.0. If your device name differs, update `.mobilebuildmcp/config.yaml` or pass its ID to each command.

The project config in `.mobilebuildmcp/config.yaml` selects the `dressed` Debug scheme and the named iOS 27.0 iPhone 17 Pro simulator. Find its ID with `mobilebuildmcp simulator list`; use `--simulator-id` when multiple devices have similar names.

## Test account for interactive checks

Sign in through the normal app screen with a dedicated development account. Keep its credentials outside the repository and do not use personal data in that account.

Launch the app without `-mockSignedIn` or `-mockSession`. These launch flags bypass Firebase authentication and must not be used to claim the real sign-in flow works. The existing fixture-backed XCUITests use `-mockSignedIn` to isolate their import flows; run a separate real-account check for authentication and signed-in behavior.

Use a normally signed build when installing or launching the app for Firebase Auth checks. `CODE_SIGNING_ALLOWED=NO` is useful for a compile-only simulator build, but installing that output leaves it without a usable app signing identity for Keychain access. Firebase Auth can then report `ERROR_KEYCHAIN_ERROR` with `SecItemCopyMatching (-34018) A required entitlement is not present` during session restoration or login. Build without that override before installing or running:

```sh
xcodebuild -project dressed.xcodeproj -scheme dressed -configuration Debug \
  -destination 'platform=iOS Simulator,id=<UDID>' \
  -derivedDataPath /private/tmp/dressed-signed-build build
```

Check the resulting app with `codesign -dv --verbose=2 /private/tmp/dressed-signed-build/Build/Products/Debug-iphonesimulator/dressed.app`; its identifier should be `gtiosclub.dressed`. After installing it, relaunch without mock flags and confirm the Firebase Auth Keychain error is absent from simulator logs. If the error occurs on a signed physical-device build, inspect that build's signing and entitlements separately.

The iOS 27 simulator Photos library has three product photos for import checks: a [blue Uniqlo merino sweater](https://www.uniqlo.com/us/en/products/E469395-000/00), a [Uniqlo wide straight jeans outfit shot](https://www.uniqlo.com/us/en/products/E470542-000/01), and a [Nike Air Force 1 Low shoe](https://www.nike.com/t/air-force-1-low-mens-shoes-XVPIszaq). They are simulator-only test media; the images are not part of the repository. The outfit shot is useful for checking review of multiple visible garments.

## ImgBB key for closet cloud sync (Debug only)

After a closet save, `ClosetCloudSync` uploads the JPEG to [ImgBB](https://api.imgbb.com/) and writes the returned HTTPS URL into Firestore `imagePath` (local files still use `images/{id}.jpg` under Application Support). Do not commit an API key: create a free key at [imgbb.com](https://api.imgbb.com/), then add `IMGBB_API_KEY` next to `OPENAI_API_KEY` in your **private** Run scheme environment (Product → Scheme → Manage Schemes → duplicate `dressed`, untick **Shared**). Without the key, cloud sync is skipped and the Xcode console logs `[ClosetCloudSync] skipped … IMGBB_API_KEY not set`. **Security:** ImgBB URLs are typically world-readable; this is not the same as Firebase Storage owner rules. Aligned-outfit prefetch runs **on device** via `AlignedOutfitPrefetchCoordinator` (L1 PNG under `tryon/outfits/`; optional Firebase upload when signed in).

## OpenAI key for avatar and try-on (Debug only)

Avatar onboarding and closet try-on call the OpenAI Images API directly from Debug builds. With `FIREBASE_BLAZE_PREFETCH=1`, aligned-outfit cache can render on Blaze using the server secret; **avatar onboarding still requires `OPENAI_API_KEY` in the Run scheme** (or skip onboarding when a cloud avatar restores on sign-in). Do not put the key in source, a plist or the shared scheme. Duplicate the `dressed` scheme (Product > Scheme > Manage Schemes), untick **Shared** so it is saved under the ignored `xcuserdata/`, then add `OPENAI_API_KEY` under Run > Arguments > Environment Variables. The variable exists only when Xcode launches the app; opening the app from the home screen runs without a key. Release builds never have a key. Without one, onboarding shows "isn't turned on in this build yet" and the Avatar tab shows its empty state. Use `-mockAvatarCreator` to check the onboarding UI without a key. Each launch allows 40 paid image requests (`TryOnRequestBudget`); set `OPENAI_MAX_REQUESTS` in the same scheme to change it, and watch the Xcode console for `[TryOn] OpenAI image request n of 40`. Only test with your own photo or a consented test photo.

## On-device recognition and speed test

Camera and shared-image review start on-device recognition when a new image opens,
in both Debug and Release. They do not call the legacy loopback fixture service.
Use **Camera → On-device speed test** in Debug, or launch with `-recognitionLab`
for the isolated diagnostic. See [the #208 demo guide](recognition-speed-demo.md)
for Release comparisons, exported timings, regression tests and remaining phone checks.

The Python fixture service and Google response adapters remain separate developer
tools. Only its `--apple-vision` mode, described below, feeds the app (Debug
simulator builds); the Google and fixture modes do not change imports.
See [the recognition prototype guide](../backend/recognition/README.md) for those
legacy experiments. Historical observations below are dated explicitly.

**Pieces in the simulator:** the simulator cannot run Apple's body-pose model, so a worn outfit comes back as one whole-photo piece. To split it into Top, Bottom and Shoes, run the same Apple Vision step on your Mac while testing (local only, no cloud calls). A Debug simulator build uses it automatically for new imports; physical devices run the model themselves.

```sh
python3 backend/recognition/local_service.py --apple-vision
# Optional garment outlines: add --clothes-model <ClothesParser.mlpackage> (backend/recognition/README.md)
```

The same bridge compares catalog images for product matches, which the simulator also cannot do itself. Without it, review shows no matches.

Upload takes one photo or a product link. Closing a photo review discards it immediately; a review interrupted by quitting the app resumes on the next launch.

For a shared image, return to Dressed after finishing the iOS share sheet. The extension cannot force the app to open; Dressed presents the queued review when it becomes active. Recognition begins automatically and frames each detected piece on the photo. The photo is only a search query: for each piece review offers the three closest **catalog cutouts** (visual similarity plus colour), "None of these? Find it yourself." opens catalog search, and **Skip** leaves the piece out. Nothing from the person's photo is saved; an accepted piece is stored in the closet as the product's studio cutout (PNG), named and categorised from the product and labelled "Similar to …", never as an exact match. **Find More** on the summary adds another catalog piece by search. The catalog ships in the app as `dressed/Resources/CatalogPack.bundle`, built by [`backend/catalog/cutouts`](../backend/catalog/cutouts/README.md). Matching on the simulator needs the Mac bridge above (`/embed`); devices embed on-device.

On October 16, a real public shoe photo selected from Photos on the iOS 27 simulator opened review and automatically produced one unselected candidate. The background fallback made a 1620×785 transparent PNG; its alpha ranged from 0 to 1 and the shoe was visibly isolated. The simulator's on-device classifier returned an Espresso context error, so the candidate kept the generic name **Piece**. This verifies one plain-background cutout, not general garment segmentation or category accuracy.

## Build, run, inspect, test

### Install on a physical iPhone

1. Connect the iPhone to the Mac, unlock it, tap **Trust** if prompted, and enable **Developer Mode** in iPhone Settings if Xcode asks. Confirm it appears as a *physical* device with `xcrun devicectl list devices`.
2. In Xcode, open **Xcode → Settings… → Apple Accounts**. Sign in again if the account shows **Authentication Expired**. Complete the password and two-factor prompts yourself. Open `dressed.xcodeproj` and select the connected iPhone as the run destination.
3. Under **Signing & Capabilities**, keep **Automatically manage signing**. Use an Apple team that owns the selected app and Share Extension identifiers and the checked-in `group.gtiosclub.dressed` App Group. The checked-in team IDs came from the project's Xcode configuration; they are not necessarily the current app owner's Apple team. Ask the owner of an identifier for signing access only if you want to install that exact configuration.
4. Build and run from Xcode once. For a command-line build after signing works, substitute the phone's device ID:

   ```sh
   xcodebuild -project dressed.xcodeproj -scheme dressed -configuration Debug \
     -destination 'platform=iOS,id=<DEVICE_UDID>' \
     -derivedDataPath /private/tmp/dressed-device-build \
     -allowProvisioningUpdates build
   xcrun devicectl device install app --device <DEVICE_UDID> \
     /private/tmp/dressed-device-build/Build/Products/Debug-iphoneos/dressed.app
   xcrun devicectl device process launch --device <DEVICE_UDID> gtiosclub.dressed
   ```

Use the normal signed build for Firebase login; do not install output from `CODE_SIGNING_ALLOWED=NO`. The Debug recognition bridge at `127.0.0.1:8765` is reachable from a simulator on the Mac, not from a physical iPhone. On the phone, Camera review falls back to on-device suggestions until an authenticated remote recognition service is built.

On October 18, `Neal’s iPhone` (iPhone 15 Pro Max, iOS 26.7.1) was connected, paired, and had Developer Mode enabled. Neal refreshed Xcode's expired Apple login; the account then showed his **Personal Team** (`GN2A6926JU`). The checked-in team `WDRKBQFYRJ` was introduced in the initial project commit by another contributor. It does not establish who owns the app today. Building with Neal's Personal Team and the checked-in identifiers failed: the App Group was unavailable and Apple reported both bundle IDs unavailable to his team.

For a **local phone build under a Personal Team**, use a disposable checkout. In its `dressed.xcodeproj` build settings, set `DEVELOPMENT_TEAM` to your Personal Team for the app and Share Extension, give both targets new unique bundle IDs (for example `com.yourname.dressed.local` and `com.yourname.dressed.local.share`), and set `CODE_SIGN_ENTITLEMENTS` to an empty string for those two targets. Keep automatic signing on and build with `-allowProvisioningUpdates`. This removes the App Group entitlement, so the Share Extension cannot pass photos to the app; test imports through the app's own picker instead. The Firebase plist is still registered for `gtiosclub.dressed`, so verify login separately before relying on backend features. Do not commit these local signing edits to the shared project.

That disposable configuration built and installed on Neal's phone with bundle ID `com.nealkotval.dressed.local`. Its first launch was denied by iOS pending explicit trust of Neal's development profile on the phone; app launch and login were not yet verified. In iPhone Settings, check **General → VPN & Device Management** for the developer profile and follow its trust prompt, then launch the local app again.

From the repository root, substitute your simulator ID for `<UDID>`:

```sh
mobilebuildmcp simulator build-and-run --simulator-id <UDID> --derived-data-path /private/tmp/dressed-mobile-build
mobilebuildmcp simulator open --simulator-id <UDID>
mobilebuildmcp simulator screenshot --simulator-id <UDID>
mobilebuildmcp simulator snapshot-ui --simulator-id <UDID>
mobilebuildmcp simulator test --simulator-id <UDID> --derived-data-path /private/tmp/dressed-mobile-build
```

Use the `ui-automation` tools to tap an element reference from a fresh `snapshot-ui` result. Refresh the snapshot after navigation. Build and test responses include artifact paths for full logs and useful diagnostics. Screenshots show appearance; use accessibility snapshots, interaction, and tests to check behavior. The share flow can require App Group signing and a device; see [project docs](README.md#local-import-prototype).

### Repeatable Data feature UI checks

Create a **disposable** simulator named `Dressed Data E2E` using an installed iOS runtime. For example, with iOS 18.6 installed:

```sh
xcrun simctl create 'Dressed Data E2E' \
  com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro \
  com.apple.CoreSimulator.SimRuntime.iOS-18-6
SIMULATOR_ID=<UDID printed above> tests/run-data-feature-ui-tests.sh
```

The runner verifies the simulator name, erases that device, seeds two synthetic photos, and runs seven focused XCUITests covering photo picker handoff, Share to Dressed review and persistence, and product-link Wishlist save/relaunch. It prints an `.xcresult` path and a `screenshots` directory with exported review screenshots. The test session uses `-mockSignedIn` to isolate import behavior; run the normal signed-in app separately for Firebase authentication. The synthetic photos prove picker and review wiring, not recognition accuracy. The reader service is not started by this runner, so the product-link test covers manual fallback.

## Hot reload loop

1. Start `open -a InjectionNext`. For project file watching, use its **…or Watch Project** menu item and select this repository, or use the `watch_project` MCP tool. The Debug scheme sets `INJECTION_PROJECT_ROOT=$(SRCROOT)`, which also lets InjectionNext watch the project when the app connects.
2. Open `dressed.xcodeproj` in the same Xcode selected by `xcode-select`. **Build and run in Xcode once** on the target simulator. File watcher mode reads the Swift frontend commands from an Xcode IDE build log; a standalone `xcodebuild`/MobileBuildMCP build did not supply them in our experiment. You can instead launch Xcode from InjectionNext for supervised mode, then build there.
3. Confirm InjectionNext shows a connected simulator client and a watched project. With the local control server enabled, `printf '%s\n' '{"action":"status"}' | nc -U /tmp/InjectionNext-control.sock` reports `has_connected_client` and `watching_directories`. Use `{"action":"get_logs"}` on the same socket for compiler and injection errors. A connection alone does **not** prove injection worked.
4. Edit the body of an existing SwiftUI view that has `@ObserveInjection` and `.enableInjection()` (currently `Authentication` in `dressed/firebase/AuthPage.swift`). Save; watch for an InjectionNext success message and verify the changed text or layout in a fresh simulator screenshot **without** building, reinstalling, or relaunching. Interact with the affected control when behavior matters. Compare the observed result with the requested behavior and repeat the smallest edit.
5. Do a full rebuild for new or removed files, imports, type/property/signature changes, package or build setting changes, assets, Info.plist, extension or entitlement changes, and any edit that fails injection. Keep Xcode's compilation cache disabled for injection; this project does not explicitly enable it.

`@ObserveInjection` and `.enableInjection()` come from [Inject](https://github.com/krzysztofzablocki/Inject). The app target links [InjectionNext](https://github.com/johnno1962/InjectionNext) and Inject through Swift Package Manager. `EMIT_FRONTEND_COMMAND_LINES=YES` and `-Xlinker -interposable` are set only in the app's Debug configuration. The scheme environment variable applies to Run. Release builds do not get those Debug build settings, and the packages guard injection behavior outside Debug.

## Firebase, App Check, and App Group

### Console noise on first launch

**App Group (`group.gtiosclub.dressed`).** The prototype import inbox and Share Extension use a shared App Group. Calling `UserDefaults(suiteName:)` without a provisioned container logs `CFPrefsPlistSource` errors. The app now opens group defaults only when `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)` succeeds, and falls back to an app-local Application Support inbox when the entitlement is missing (unsigned simulator, Personal Team without the group). In-app camera and photo-picker imports still queue locally; **Share to Dressed** requires both targets signed with a team that owns the App Group.

**Firebase App Check.** The app links `FirebaseAppCheck`, so a provider factory must be set before `FirebaseApp.configure()` or the SDK can fall back to DeviceCheck token exchange. `FirebaseBootstrap` (`dressed/Common/Firebase/FirebaseBootstrap.swift`) configures in `DressedAppDelegate.application(_:willFinishLaunchingWithOptions:)` and `DressedApp.init()`:

| Build | Behavior |
| --- | --- |
| **Debug** (default) | `LocalOnlyAppCheckProviderFactory` — in-memory token, no DeviceCheck or App Check API calls |
| **Debug** + Run argument `-enableAppCheck` | `AppCheckDebugProviderFactory` before `FirebaseApp.configure()` — use when testing enforcement |
| **Debug / Release** + `-skipAppCheck` | Same local-only provider as default Debug |
| **Release** | `AppAttestProviderFactory` before `FirebaseApp.configure()` |

**Production / maintainers (once per Firebase project `out-fitted`):**

1. In [Google Cloud Console](https://console.cloud.google.com/apis/library/firebaseappcheck.googleapis.com?project=out-fitted), enable **Firebase App Check API**.
2. In Firebase Console → App Check, register the iOS app and configure enforcement per product when ready.
3. For simulator or `-enableAppCheck` runs, copy the **App Check debug token** from Xcode logs into Firebase Console → App Check → Manage debug tokens.

Students do not need step 1–3 for routine local Auth and closet work unless they opt into `-enableAppCheck`.

**GoogleUtilities App Delegate swizzler.** `DressedAppDelegate` runs `FirebaseBootstrap.configureIfNeeded()` in `willFinishLaunching`. `FirebaseAppDelegateProxyEnabled` is `NO` in `config/DevelopmentInfo.plist` and Debug/Release build settings to avoid the swizzler warning.

**Safe to ignore in local dev:** InjectionNext / PointerUI / gesture-gate messages during hot reload; `nw_endpoint` TCP errors that follow a one-time Firebase failure after dismissing App Check setup.

### App Group for Share Extension on a device

Register `group.gtiosclub.dressed` under the Apple Developer account for **both** `gtiosclub.dressed` and the Share Extension bundle ID, with matching entitlements in signed builds. Open Dressed and sign in once so `activeOwnerId` is written to group storage before sharing from another app.

## Troubleshooting

- `Could not locate command for ...swift` or `Logs dir not initialised`: build once **in Xcode**, verify `EMIT_FRONTEND_COMMAND_LINES=YES` in Debug, select the watched repository, and retry the source edit. Do not count the earlier failed edit as a successful injection.
- Connected but unchanged screen: inspect `get_logs`, confirm the edited view is visible and uses Inject, confirm the app process stayed alive, then do a full rebuild if necessary. Swift declarations and assets generally require one.
- No simulator interaction: open the Simulator frontend, get a fresh accessibility snapshot, and use the current element reference; duplicate device names require `--simulator-id`.
- Xcode IDE MCP tools may prompt for per-agent project access. Opening the workspace in Xcode alone does not grant that access. Approve it in Xcode if prompted; the MobileBuildMCP CLI simulator workflow works independently.
- If InjectionNext still fails after an IDE build, inspect its logs and current [InjectionNext setup guide](https://github.com/johnno1962/InjectionNext). [InjectionIII](https://github.com/johnno1962/InjectionIII) is the fallback, but stop InjectionNext first so only one injection engine runs. Do not alter the system Swift toolchain to troubleshoot.

## Disable or remove

Quit InjectionNext and run `defaults delete com.johnholdsworth.InjectionNext mcpServer` to disable its control server. Remove its entry from your user-level Codex configuration; remove the MobileBuildMCP entry from `.codex/config.toml` only if the whole team no longer uses it. Remove the injection package references and Debug settings from `dressed.xcodeproj/project.pbxproj`, the Run scheme variable, and the `import Inject`/observation hooks in `AuthPage.swift` to remove hot reload from the project. Optionally uninstall the two local applications and the copied MCP server. MobileBuildMCP can be removed with the package manager used to install it.

## Verification record (2026-10-16)

- macOS 27.0.1, Xcode 27.0, Swift toolchain 6.4; project Swift language version 5.0; iOS target 18.0.
- Debug and Release simulator builds passed on iPhone 16 Pro iOS 18.6 (`B01F45A7-7BB5-41A9-B5AC-B8CB18AE5860`). Debug app launch, screenshot, accessibility snapshot, and tap changing sign in to create account and back passed.
- InjectionNext 2.0.1 was installed from its signed, notarized release. The first controlled title edit failed because it lacked an Xcode IDE compile log. After an IDE build, a second edit compiled in 587 ms and the screenshot showed the changed title without a build, install, or relaunch. The original title returned after a second 313 ms injection. Simulator app PID 43565 stayed running. The temporary text is reverted.
- The first full UI test run passed 2 of 3 cases. `testManualPieceWhenNoSuggestions` failed because its `Piece name` field was below the tappable area when the test tried to type. After the test was adjusted to scroll it into view, the full suite passed: 3 tests, 0 failures.
- The app was relaunched without mock flags, signed in with the test account above, and reached the Camera tab. This separately verifies the real authentication path in the simulator.
- The app also built and launched on the iOS 27.0 iPhone 17 Pro simulator (`FD33AE58-4F68-4424-9D01-5BC234410D90`). Real test-account sign-in succeeded there, and an agent screenshot showed the My Closet screen. This is the newest runtime installed with Xcode 27.0 on this Mac; Apple's latest public iOS patch release at the time was [27.0.1](https://support.apple.com/en-us/100100).

On October 18, an app installed from a `CODE_SIGNING_ALLOWED=NO` build reproduced Firebase Auth's `SecItemCopyMatching (-34018)` startup error on that simulator. The unsigned output identified itself as `dressed` and had no usable signing identity. Rebuilding without that override produced the expected `gtiosclub.dressed` identifier; after installation, Firebase restored the existing test session and the startup Keychain error was absent. This checks session restoration, not a fresh credential submission or a physical-device build.

## Account and catalog checks (December 1)

Normal Debug and Release accounts start empty. Do not use `-skipDemoCloset` to
claim this works: no opt-out flag should be needed. Demo clothing now requires
`-mockSignedIn -seedDemoCloset`, and fictional Friends posts require
`-mockSignedIn -seedFriendsFixture`. Existing `-seedClosetFixture` UI tests still
work in mocked sessions even when `-skipDemoCloset` is present.

Normal catalog browsing uses Firestore and reads all pages; the bundle is only
a cutout/vector cache. Use the normal Firebase sign-in to verify it.

December 1 verification: the original empty-account regression failed with 10
clothing items and 2 outfits before the seeding guard changed. The corrected
account-default, Firestore-catalog, catalog-matching and post-publication suites
pass 22 tests. Firebase emulator access checks pass 22 tests, including pagination
past 200 records, guest denial and author impersonation denial. The app builds and
launches on the iOS simulator without mock launch flags. A fresh-account signup
walkthrough has not been completed; unit tests are not a substitute for that UI check.
SwiftLint is unavailable in this environment. Existing actor-isolation warnings
remain outside this change.
