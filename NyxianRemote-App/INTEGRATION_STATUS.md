# NyxianRemote integration status

## Changes in this package

- Preserved the existing SwiftUI dashboard and manual IP entry.
- Persisted the selected console IP, display name, and discovered host ID with `UserDefaults`.
- Added IPv4 validation for manually entered and discovered addresses.
- Removed the misleading generic C++ test status from the dashboard.
- Updated the pairing screen to state clearly that no registration is performed and that credentials are not saved or transmitted.
- Made the Objective-C++ bridge report the actual runtime state instead of claiming that Chiaki is ready.
- Set the Nyxian project deployment target to iOS 16.3 to match the already-built core target.
- Added the local-network usage description and Bonjour service declaration.
- Fixed strict C compilation issues in `BridgeTest.c` (`strncasecmp`, feature macros).

## Verified here

- `Config/Project.plist` parses successfully.
- `BridgeTest.c` compiles with Clang C11 using `-Wall -Wextra -Werror` on the host.
- The included static archive is named `liblibchiaking.a` and its archive members are legacy unity objects. This ZIP does not contain the complete Chiaki-ng iOS archive set or its public headers.

## Not implemented / blocked by missing inputs

This ZIP alone does not provide enough material to implement and validate real Chiaki-ng registration or Remote Play streaming. In particular, it does not include:

- the matching `liblibchiaking_chiaki_ng.a` archive;
- the matching crypto/OpenSSL and dependency archives from the successful iOS Actions build;
- the Chiaki-ng public headers and generated configuration headers for that exact build;
- a confirmed Nyxian builder linker configuration for those archives.

Therefore real pairing, PS5 authentication, stream setup, video decoding/display, audio, and controller input are intentionally not represented as working. The pairing button remains an explicit unavailable state rather than falsely reporting success.

## Integration requirement

Use the complete iOS artifact bundle produced by GitHub Actions run `45478065843`, including `liblibchiaking_chiaki_ng.a`, `liblibchiaking.a`, crypto and dependency archives, and the matching include tree. The exact matching build artifacts and headers must be integrated together; do not mix this ZIP's legacy archive with a different Chiaki-ng build.
