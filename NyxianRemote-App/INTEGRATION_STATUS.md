# NyxianRemote integration status

## Implemented in this update

- Added a real Chiaki-ng runtime in the Objective-C++ bridge using the iOS ARM64 Chiaki-ng archives.
- Wired the stock POSIX network provider, the Chiaki-ng OpenSSL crypto provider, and the native iOS `NSURLSession` HTTP provider into `ChiakiNg::open`.
- Added a Keychain-backed `ConsoleStore` that persists PS5 registration keys and console metadata across app launches.
- Connected the pairing screen to `KnownConsoles::pair_at_home` for PS5 local-network registration.
- Added Base64 PSN Account ID parsing through Chiaki-ng's `AccountId::from_base64` and strict eight-digit PIN parsing through `PairingPin::parse`.
- Added secure storage for the account's local home-user record through the existing encrypted credential store.
- Added user-facing registration failure messages and preserved the existing UDP PS5 discovery function.
- Updated XcodeGen sources so the iOS provider/store implementations are actually compiled into the app.
- Fixed the build workflow to unpack the nested `chiaki-ng-ios-arm64.tar.gz` payload into the expected `BuildArtifacts/include` and `BuildArtifacts/lib` paths.
- Enabled iOS local-network ATS access while retaining system TLS validation for HTTPS requests.

## Validation performed in this environment

- The supplied iOS artifact archive passed extraction and integrity checks.
- The Chiaki-ng static archive members inspected as Mach-O ARM64 objects.
- `PairingView.swift` passed Swift parser validation.
- `project.yml` and the iOS GitHub Actions workflow passed YAML parsing.
- The public Chiaki-ng API usage and the portable C++ store sources passed C++23 syntax checks.

## Not yet verified

This environment does not contain Xcode or the iOS SDK, so a complete iOS link/build could not be run here. The GitHub Actions macOS workflow must complete successfully before the resulting IPA can be considered build-verified. A real registration attempt also requires a PS5 that is awake, on the same local network, has Remote Play enabled, and is displaying a fresh registration code.

## Scope boundary

This update implements the **local PS5 registration/pairing phase**. It does not claim that Remote Play streaming, video/audio playout, controller input, wake-from-rest, or internet pairing are complete. Those require their own end-to-end integration and testing after pairing is confirmed.
