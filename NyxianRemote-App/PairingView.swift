import SwiftUI
import Foundation

@_silgen_name("nyxian_pair_ps5")
private func nyxian_pair_ps5(_ ip: UnsafePointer<CChar>, _ accountID: UnsafePointer<CChar>, _ pin: UnsafePointer<CChar>) -> UnsafePointer<CChar>

// MARK: - Pairing View

struct PairingView: View {

    let consoleName: String
    let consoleIP: String
    let onPaired: (String, String, String, String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var accountID = ""
    @State private var remotePIN = ""
    @State private var isPaired = false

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

                            Text("Register this iPhone with your PS5 over your home network.")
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
                                    value.filter { $0.isASCII && $0.isNumber }.prefix(8)
                                )
                            }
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

                        Text("Your account record and pairing keys are stored on this iPhone. Pairing requires the PS5 to be awake, on the same network, and showing its current Remote Play registration code.")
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
        !accountID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && remotePIN.count == 8 && !isPaired
    }

    private func beginRegistration() {
        let cleanedAccount = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedPIN = remotePIN.filter { $0.isASCII && $0.isNumber }
        guard cleanedPIN.count == 8 else {
            message = "Enter the current 8-digit code displayed by your PS5."
            isError = true
            return
        }

        isRegistering = true
        isError = false
        message = "Connecting to your PS5 and registering this device…"

        let targetIP = consoleIP
        let fallbackConsoleName = consoleName

        Task.detached(priority: .userInitiated) {
            let jsonPointer = targetIP.withCString { ipPointer in
                cleanedAccount.withCString { accountPointer in
                    cleanedPIN.withCString { pinPointer in
                        nyxian_pair_ps5(ipPointer, accountPointer, pinPointer)
                    }
                }
            }
            let json = String(cString: jsonPointer)
            let data = Data(json.utf8)
            let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let success = payload?["success"] as? Bool ?? false
            let resultMessage = payload?["message"] as? String ?? "The pairing engine returned an unreadable response."
            let pairedName = payload?["consoleName"] as? String ?? fallbackConsoleName

            await MainActor.run {
                isRegistering = false
                message = resultMessage
                isError = !success
                if success {
                    isPaired = true
                    let hardwareID = payload?["hardwareID"] as? String ?? ""
                    onPaired(pairedName, targetIP, hardwareID, cleanedAccount)
                    accountID = ""
                    remotePIN = ""
                    message = "✓ Registered with \(pairedName). \(resultMessage)"
                }
            }
        }
    }
}
