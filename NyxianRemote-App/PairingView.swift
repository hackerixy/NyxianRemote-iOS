import SwiftUI
import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import SafariServices

@_silgen_name("nyxian_pair_ps5")
private func nyxian_pair_ps5(_ ip: UnsafePointer<CChar>, _ accountID: UnsafePointer<CChar>, _ pin: UnsafePointer<CChar>) -> UnsafePointer<CChar>
@_silgen_name("nyxian_reset_psn_pair_status")
private func nyxian_reset_psn_pair_status()
@_silgen_name("nyxian_pair_ps5_via_psn")
private func nyxian_pair_ps5_via_psn() -> UnsafePointer<CChar>
@_silgen_name("nyxian_psn_pair_status")
private func nyxian_psn_pair_status() -> UnsafePointer<CChar>

// MARK: - Pairing View

struct PairingView: View {

    let consoleName: String
    let consoleIP: String
    let onPaired: (String, String, String, String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var accountID = ""
    @State private var remotePIN = ""
    @State private var isPaired = false
    @State private var isPsnPairing = false
    @State private var psnPairState = "idle"
    @State private var psnQRURL = ""
    @State private var showApprovalBrowser = false
    @State private var approvalBrowserURL: URL?
    @State private var psnUserCode = ""
    @State private var psnPairElapsed: TimeInterval = 0
    @State private var psnPairAttempt = 0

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

                            Text("Pair using your PlayStation account or register locally with a console code.")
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

                        // Password-free PSN pairing
                        VStack(alignment: .leading, spacing: 12) {
                            Label("PAIR WITHOUT A CONSOLE PIN", systemImage: "qrcode")
                                .font(.caption.bold()).tracking(1).foregroundStyle(accent)
                            Text("Sign in through PlayStation's QR approval. Nyxian will find the PS5 on your account and pair through Remote Play.")
                                .font(.footnote).foregroundStyle(.gray)
                            if !psnQRURL.isEmpty {
                                if let image = makeQRImage(from: psnQRURL) {
                                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                                        .frame(width: 190, height: 190).padding(12).background(.white)
                                        .clipShape(RoundedRectangle(cornerRadius: 14)).frame(maxWidth: .infinity)
                                } else {
                                    Text("QR image could not be rendered. Use the approval link below.")
                                        .font(.caption).foregroundStyle(.orange).frame(maxWidth: .infinity)
                                }
                                Text("Scan with another device, or open the approval page below.")
                                    .font(.caption).foregroundStyle(.gray).frame(maxWidth: .infinity)
                                if let approvalURL = URL(string: psnQRURL), ["https", "http"].contains(approvalURL.scheme?.lowercased() ?? "") {
                                    Button {
                                        approvalBrowserURL = approvalURL
                                        showApprovalBrowser = true
                                    } label: {
                                        Label("Open PlayStation approval", systemImage: "safari")
                                            .font(.subheadline.bold())
                                            .foregroundStyle(accent)
                                            .frame(maxWidth: .infinity)
                                    }
                                } else {
                                    Text("PlayStation returned an invalid approval URL.").font(.caption).foregroundStyle(.red)
                                }
                                if !psnUserCode.isEmpty {
                                    Text("Approval code: \(psnUserCode)")
                                        .font(.system(size: 19, weight: .bold, design: .monospaced))
                                        .foregroundStyle(.white).frame(maxWidth: .infinity)
                                }
                            }
                            Button { beginPSNPairing() } label: {
                                HStack {
                                    if isPsnPairing { ProgressView().tint(.white) }
                                    Text(isPsnPairing ? psnButtonTitle : "Pair with PlayStation Account")
                                        .fontWeight(.bold)
                                }
                                .frame(maxWidth: .infinity).padding().background(accent)
                                .foregroundStyle(.white).clipShape(RoundedRectangle(cornerRadius: 14))
                            }
                            .disabled(isPsnPairing || isPaired || isRegistering)
                            if isPsnPairing {
                                HStack(spacing: 8) {
                                    ProgressView().tint(accent)
                                    Text("Elapsed \(elapsedText)")
                                        .font(.caption.monospacedDigit()).foregroundStyle(.gray)
                                    if psnPairAttempt > 0 {
                                        Text("QR attempt \(psnPairAttempt)/10")
                                            .font(.caption.monospacedDigit()).foregroundStyle(.gray)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .center)
                            }
                        }
                        .padding().background(.white.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 18))

                        HStack {
                            Rectangle().fill(.white.opacity(0.12)).frame(height: 1)
                            Text("OR MANUAL LOCAL PAIRING").font(.system(size: 10, weight: .bold))
                                .tracking(1).foregroundStyle(.gray).fixedSize()
                            Rectangle().fill(.white.opacity(0.12)).frame(height: 1)
                        }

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

                        Text("Your PSN sign-in and pairing keys are stored securely on this iPhone. QR pairing requires the PS5 to be registered to the same PSN account with Remote Play enabled. Manual local pairing requires the console's current 8-digit registration code.")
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
            .sheet(isPresented: $showApprovalBrowser) {
                if let url = approvalBrowserURL {
                    PlayStationApprovalSheet(url: url)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var canRegister: Bool {
        !accountID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && remotePIN.count == 8 && !isPaired && !isPsnPairing
    }

    private var elapsedText: String {
        let total = max(0, Int(psnPairElapsed))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private var psnButtonTitle: String {
        switch psnPairState {
        case "preparing": return "Preparing PlayStation sign-in…"
        case "awaiting_approval": return "Waiting for PlayStation approval…"
        case "signing_in", "diagnosing": return "Signing in to PlayStation…"
        case "signed_in", "listing": return "Finding your PS5…"
        case "opening_session": return "Opening PSN session…"
        case "waking_console": return "Waking your PS5…"
        case "connecting": return "Connecting to your PS5…"
        case "registering", "pairing": return "Registering this iPhone…"
        case "saving": return "Saving secure pairing…"
        default: return "Pairing with PlayStation…"
        }
    }

    private func makeQRImage(from value: String) -> UIImage? {
        guard !value.isEmpty, let data = value.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = CIContext().createCGImage(scaled, from: scaled.extent.integral) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    private func beginPSNPairing() {
        guard !isPsnPairing else { return }
        isPsnPairing = true
        psnQRURL = ""
        psnUserCode = ""
        psnPairElapsed = 0
        psnPairAttempt = 0
        psnPairState = "preparing"
        message = "Starting secure PlayStation Network sign-in…"
        isError = false

        // Reset synchronously before polling so a previous attempt's terminal
        // failure cannot be mistaken for the result of this new attempt.
        nyxian_reset_psn_pair_status()
        Task.detached(priority: .userInitiated) { _ = nyxian_pair_ps5_via_psn() }

        Task {
            let startedAt = Date()
            while isPsnPairing {
                let raw = String(cString: nyxian_psn_pair_status())
                if let data = raw.data(using: .utf8),
                   let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let state = payload["state"] as? String ?? "working"
                    psnPairState = state
                    message = payload["message"] as? String ?? "Contacting PlayStation Network…"
                    psnQRURL = payload["qrURL"] as? String ?? ""
                    psnUserCode = payload["userCode"] as? String ?? ""
                    psnPairElapsed = payload["elapsedSeconds"] as? Double
                        ?? Date().timeIntervalSince(startedAt)
                    psnPairAttempt = payload["attempt"] as? Int ?? psnPairAttempt
                    if state == "success" {
                        let name = payload["consoleName"] as? String ?? "PlayStation 5"
                        let hardwareID = payload["hardwareID"] as? String ?? ""
                        let account = payload["accountID"] as? String ?? ""
                        isPsnPairing = false
                        isPaired = true
                        isError = false
                        message = "✓ Successfully paired with \(name). Your PSN account and secure pairing keys are saved on this iPhone."
                        onPaired(name, "", hardwareID, account)
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        dismiss()
                        break
                    }
                    if state == "failed" {
                        isPsnPairing = false
                        isError = true
                        break
                    }
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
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


private struct PlayStationApprovalSheet: View {
    @Environment(\\.dismiss) private var dismiss
    let url: URL

    var body: some View {
        SafariApprovalController(url: url)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.white.opacity(0.16), in: Circle())
                    }
                    .accessibilityLabel("Close PlayStation approval")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.black)
            }
            .ignoresSafeArea(edges: .bottom)
            .preferredColorScheme(.dark)
    }
}

private struct SafariApprovalController: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.dismissButtonStyle = .close
        controller.preferredControlTintColor = .systemBlue
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) { }
}
