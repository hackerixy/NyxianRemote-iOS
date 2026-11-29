# PS5 pairing implementation

1. The app creates a `ChiakiNg` instance with the iOS network, OpenSSL crypto, and `NSURLSession` HTTP providers.
2. The user supplies the PS5 IP address, Base64 PSN Account ID, and the eight-digit code currently displayed by the PS5.
3. The bridge validates the account ID and PIN using Chiaki-ng's own value types.
4. Chiaki-ng creates or reuses a local home-user record and calls `KnownConsoles::pair_at_home` for a PS5.
5. Chiaki-ng receives the console's pairing keys. The `ChiakiConsoleStore` writes the keys and console metadata to a Keychain item marked `WhenUnlockedThisDeviceOnly`.
6. The encrypted credential store persists the local account record. The console store restores pairings when the app opens again.

The registration flow is local-network pairing; it does not sign the user into PSN or enable internet pairing. Do not share the Base64 account ID or registration PIN. A new PIN should be generated on the console for each retry.
