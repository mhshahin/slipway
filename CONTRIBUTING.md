# Contributing to Slipway

Bug reports, fixes and features are welcome. For a larger change, please open an issue first so we can agree on the approach before you write the code.

## Report a bug

Include your macOS version, the Slipway and Xray versions, the connection mode, and the server's protocol and transport. For connection problems, **Settings → Components → Copy Diagnostics** collects the firewall rules, routes, DNS settings and core log.

Read the diagnostics before you post them. Server passwords and IDs are left out, but the server's address, your network's routes and names from the core log are not.

Never post share links or subscription URLs. They contain your credentials.

## Build

You need macOS 14 or later and a Swift 6 toolchain, either Xcode or the Command Line Tools.

```sh
scripts/build-app.sh          # build/Slipway.app, with Xray and the geo files inside
scripts/make-dmg.sh           # build/Slipway-<version>-macOS-<architecture>.dmg and its SHA-256
scripts/dev-install.sh        # build, replace /Applications/Slipway.app, reinstall the helper (asks for sudo)
```

Set `VERSION=1.2.3` to stamp a version. The build is for your Mac's own architecture; there is no universal build.

`build-app.sh` downloads the pinned Xray release and the latest geo files and checks their SHA-256 sums. The app is signed ad hoc unless you set `SIGN_IDENTITY="Developer ID Application: …"`.

An ad-hoc signature changes with every build, and the helper only trusts the exact app that installed it. That is why `dev-install.sh` reinstalls the helper each time.

Swift and Clang caches stay inside `build/`. If your environment prevents SwiftPM from starting its own sandbox, set `SLIPWAY_DISABLE_BUILD_SANDBOX=1`.

## Test

```sh
scripts/test.sh                           # everything; feeds generated configs to the real Xray
scripts/test.sh --filter Routing          # one part
SLIPWAY_NETWORK_TESTS=1 scripts/test.sh   # also checks local UDP and TCP DNS with a running Xray
```

Please add a test when you change link parsing, routing, the Xray config or the firewall rules. CI runs the tests and builds a disk image on Apple silicon and Intel for every pull request.

`slipwayctl` checks a subscription or a single link from the terminal, without the app or the helper:

```sh
swift build --product slipwayctl
XRAY_BIN=build/vendor/xray .build/debug/slipwayctl sub 'https://provider.example/sub/…'
XRAY_BIN=build/vendor/xray .build/debug/slipwayctl ping 'vless://…'
```

## Project layout

```
Sources/SlipwayKit      Link parsing, subscriptions, routing, Xray configs, pf rules, delay tests
Sources/Slipway         The SwiftUI app
Sources/SlipwayHelper   The root helper
Sources/slipwayctl      Command-line checks
Tests/SlipwayKitTests   Unit tests
Resources               Info.plist, icon, helper install scripts
scripts                 Build, fetch and packaging scripts
```

[docs/how-it-works.md](docs/how-it-works.md) explains how the parts fit together. Two rules matter most in review:

- The app never sends raw Xray JSON, executables or file paths to the root helper. It sends typed requests, and the helper validates them.
- If a request or status type changes shape, raise `HelperConstants.protocolVersion` so the app asks for a helper reinstall.

To redraw the icon from `Resources/AppIcon.svg`, run `scripts/make-icon.sh` (needs `brew install librsvg`).

## "Invalid manifest" errors

If `swift build` fails with "Invalid manifest" and an undefined `Package.__allocating_init` symbol, your Command Line Tools install has an old `PackageDescription.private.swiftinterface` left over. The build scripts work around it. Reinstalling the Command Line Tools fixes it for good.

## Release

Maintainers push a version tag:

```sh
git tag v1.3.0
git push origin v1.3.0
```

The release workflow runs the tests, builds both disk images with that version, and publishes them with checksums and build provenance. A tag like `v1.4.0-beta.1` becomes a pre-release.
