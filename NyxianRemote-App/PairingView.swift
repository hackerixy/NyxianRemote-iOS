import SwiftUI
import Security

// MARK: - Keychain

enum NyxianKeychain {

    static func save(_ value: String, for key: String) -> Bool {
        guard let data = value.data(using: .utf8) else {
            return false
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.example.NyxianRemote",
            kSecAttrAccount as String: key
        ]

        SecItemDelete(query as CFDictionary)

        var attributes = query
        attributes[kSecValueData as String] = data

        return SecItemAdd(
            attributes as CFDictionary,
            nil
        ) == errSecSuccess
    }

    static func read(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.example.NyxianRemote",
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: CFTypeRef?

        guard SecItemCopyMatching(
            query as CFDictionary,
            &result
        ) == errSecSuccess,
        let data = result as? Data else {
            return nil
        }

        return String(data: data, encoding: .utf8)
    }

    static func delete(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.example.NyxianRemote",
            kSecAttrAccount as String: key
        ]

        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Pairing View

struct PairingView: View {

    let consoleName: String
    let consoleIP: String

    @Environment(\.dismiss) private var dismiss

    @State private var accountID = ""
    @State private var remotePIN = ""
    @State private var consolePIN = ""

    @State private var isRegistering = false
    @State private var message = "Enter your PSN Account ID and Remote Play PIN."
    @State private var isError = false

    private let background = Color(
        red: 0.025,
        green: 0.04,
        blue: 0.09
    )

    private let accent = Color(
        red: 0.35,
        green: 0.55,
        blue: 1.0
    )

    var body: some View {
        NavigationStack {
            ZStack {
                background.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {

                        VStack(alignment: .leading, spacing: 8) {
                            Text("PAIR CONSOLE")
                                .font(.system(size: 12, weight: .bold))
                                .tracking(2)
                                .foregroundStyle(accent)

                            Text("Connect your PlayStation")
                                .font(.system(size: 27, weight: .bold))
                                .foregroundStyle(.white)

                            Text("Register your console for Remote Play.")
                                .foregroundStyle(.gray)
                        }

                        // Console information

                        VStack(alignment: .leading, spacing: 12) {
                            Label(
                                "YOUR CONSOLE",
                                systemImage: "playstation.logo"
                            )
                            .font(.caption.bold())
                            .foregroundStyle(accent)

                            Text(consoleName)
                                .font(.title3.bold())
                                .foregroundStyle(.white)

                            Label(
                                consoleIP,
                                systemImage: "network"
                            )
                            .font(.subheadline)
                            .foregroundStyle(.gray)
                        }
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.white.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 18))

                        // PSN Account ID

                        VStack(alignment: .leading, spacing: 9) {
                            Text("PSN ACCOUNT ID")
                                .font(.caption.bold())
                                .tracking(1)
                                .foregroundStyle(.gray)

                            TextField(
                                "Enter Base64 Account ID",
                                text: $accountID
                            )
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding()
                            .background(.white.opacity(0.07))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(.white)
                        }

                        // Remote Play PIN

                        VStack(alignment: .leading, spacing: 9) {
                            Text("REMOTE PLAY PIN")
                                .font(.caption.bold())
                                .tracking(1)
                                .foregroundStyle(.gray)

                            SecureField(
                                "8-digit registration code",
                                text: $remotePIN
                            )
                            .keyboardType(.numberPad)
                            .padding()
                            .background(.white.opacity(0.07))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(.white)
                            .onChange(of: remotePIN) { value in
                                remotePIN = String(
                                    value.filter(\.isNumber).prefix(8)
                                )
                            }
                        }

                        // Optional console PIN

                        VStack(alignment: .leading, spacing: 9) {
                            Text("CONSOLE LOGIN PIN (OPTIONAL)")
                                .font(.caption.bold())
                                .tracking(1)
                                .foregroundStyle(.gray)

                            SecureField(
                                "Console user PIN",
                                text: $consolePIN
                            )
                            .keyboardType(.numberPad)
                            .padding()
                            .background(.white.opacity(0.07))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(.white)
                        }

                        // Registration button

                        Button {
                            beginRegistration()
                        } label: {
                            HStack {
                                if isRegistering {
                                    ProgressView()
                                        .tint(.white)
                                }

                                Text("Register PlayStation")
                                    .fontWeight(.bold)
                            }
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(
                                canRegister ? accent : .gray.opacity(0.35)
                            )
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                        }
                        .disabled(!canRegister || isRegistering)

                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(isError ? .red : .gray)

                        Text(
                            "Pairing is not available in this build. Your account ID and PIN are not saved or transmitted."
                        )
                        .font(.caption)
                        .foregroundStyle(.gray.opacity(0.8))
                    }
                    .padding(22)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") {
                        dismiss()
                    }
                    .foregroundStyle(.white)
                }
            }
            .toolbarBackground(background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
    }

    private var canRegister: Bool {
        !accountID.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).isEmpty && remotePIN.count == 8
    }

    private func beginRegistration() {
        // Actual Chiaki-ng registration is not connected yet.
        // Do not store or pretend to register credentials here.

        message = "Registration engine not connected yet."
        isError = true
    }
}
