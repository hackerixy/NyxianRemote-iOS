import SwiftUI
import Darwin

@_silgen_name("nyxian_discover_ps5")
private func nyxian_discover_ps5() -> UnsafePointer<CChar>

struct ContentView: View {
    @State private var showAddConsole = false
    @State private var showPairing = false
    @State private var showSettings = false
    @State private var showPlayer = false
    @State private var showWatchParty = false

    @State private var consoleIP = ""
    @AppStorage("nyxian.savedConsoleIP") private var savedIP = ""
    @AppStorage("nyxian.savedConsoleName") private var consoleName = "My PlayStation 5"
    @AppStorage("nyxian.savedHostID") private var hostID = ""
    @AppStorage("nyxian.consolePaired") private var isPaired = false
    @AppStorage("nyxian.pairedHardwareID") private var pairedHardwareID = ""
    @AppStorage("nyxian.pairedAccountID") private var pairedAccountID = ""
    @AppStorage("nyxian.connectionMode") private var connectionMode = "local"
    @State private var showNotice = false
    @State private var notice = ""

    @State private var connectionStatus = "Ready to search"
    @State private var isSearching = false
    @State private var discovered = false

    private let background = Color(
        red: 0.035,
        green: 0.045,
        blue: 0.085
    )

    var body: some View {
        NavigationStack {
            ZStack {
                background.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 25) {
                        header

                        VStack(alignment: .leading, spacing: 8) {
                            Text("REMOTE PLAY")
                                .font(.system(size: 11, weight: .bold))
                                .tracking(3)
                                .foregroundStyle(.blue)

                            Text("Your games.\nYour screen.")
                                .font(.system(size: 36, weight: .bold))
                                .foregroundStyle(.white)
                        }

                        consoleCard
                        connectionCard
                        discoveryCard
                        watchPartyCard

                        if discovered {
                            discoveredConsoleCard
                        }

                        VStack(alignment: .leading, spacing: 14) {
                            sectionTitle("QUICK ACCESS")

                            HStack(spacing: 12) {
                                Button { showPlayer = true } label: {
                                    quickCard(icon: "gamecontroller.fill", title: "Controller", subtitle: "Open player controls")
                                }
                                .buttonStyle(.plain)

                                Button { showSettings = true } label: {
                                    quickCard(icon: "slider.horizontal.3", title: "Settings", subtitle: "Stream & performance")
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        VStack(alignment: .leading, spacing: 12) {
                            sectionTitle("NETWORK STATUS")

                            HStack(spacing: 12) {
                                Circle()
                                    .fill(statusColor)
                                    .frame(width: 9, height: 9)

                                Text(connectionStatus)
                                    .font(.system(size: 14))
                                    .foregroundStyle(.white)

                                Spacer()

                                if isSearching {
                                    ProgressView()
                                        .tint(.white)
                                }
                            }
                            .padding(16)
                            .background(.white.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle("REMOTE PLAY ENGINE")
                            Text("Local discovery and PSN-based internet pairing are supported. Pair your PS5 with your PlayStation Network account, then start Remote Play in local or internet mode.")
                                .font(.system(size: 13))
                                .foregroundStyle(.gray)
                                .padding(16)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.white.opacity(0.06))
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                        }

                        Text("NYXIAN REMOTE • VERSION 1.0")
                            .font(.system(size: 10, weight: .medium))
                            .tracking(2)
                            .foregroundStyle(.gray.opacity(0.7))
                            .frame(maxWidth: .infinity)
                    }
                    .padding(22)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .alert("Nyxian Remote", isPresented: $showNotice) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(notice)
            }

            .sheet(isPresented: $showAddConsole) {
                addConsoleSheet
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
            }

            .sheet(isPresented: $showPairing) {
                PairingView(
                    consoleName: consoleName,
                    consoleIP: savedIP
                ) { pairedName, pairedIP, hardwareID, accountID in
                    consoleName = pairedName
                    savedIP = pairedIP
                    pairedHardwareID = hardwareID
                    pairedAccountID = accountID
                    if pairedIP.isEmpty { connectionMode = "remote" }
                    isPaired = true
                    connectionStatus = "Paired with \(pairedName)"
                    discovered = true
                }
            }
            .sheet(isPresented: $showSettings) {
                StreamingSettingsView()
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .fullScreenCover(isPresented: $showPlayer) {
                RemotePlayView(
                    consoleName: consoleName,
                    consoleIP: savedIP,
                    accountID: pairedAccountID,
                    hardwareID: pairedHardwareID,
                    connectionMode: connectionMode
                )
            }
            .fullScreenCover(isPresented: $showWatchParty) {
                WatchPartyLobbyView(mode: .join)
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: "playstation.logo")
                .font(.system(size: 27, weight: .bold))
                .foregroundStyle(.white)

            Text("NYXIAN")
                .font(.system(size: 20, weight: .black))
                .tracking(2)
                .foregroundStyle(.white)

            Text("REMOTE")
                .font(.system(size: 10, weight: .bold))
                .tracking(1)
                .foregroundStyle(.blue)

            Spacer()

            Button {
                showAddConsole = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(.white.opacity(0.1))
                    .clipShape(Circle())
            }
        }
    }

    // MARK: - Console Card

    private var consoleCard: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack {
                Label("CONSOLE", systemImage: "gamecontroller.fill")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(2)
                    .foregroundStyle(.white.opacity(0.7))

                Spacer()

                Text(isPaired ? "PAIRED" : (savedIP.isEmpty ? "NOT ADDED" : "SAVED"))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(isPaired ? .green : (savedIP.isEmpty ? .orange : .yellow))
            }

            Image(systemName: "playstation.logo")
                .font(.system(size: 65))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)

            Text(savedIP.isEmpty ? "No console added" : consoleName)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white)

            Text(
                isPaired && savedIP.isEmpty
                ? "Paired through PlayStation Network"
                : (savedIP.isEmpty ? "Find your PS5 or add it manually." : "IP address: \(savedIP)")
            )
            .font(.system(size: 13))
            .foregroundStyle(.white.opacity(0.65))

            Button {
                showAddConsole = true
            } label: {
                Label(
                    savedIP.isEmpty ? "Add Manually" : "Edit Console",
                    systemImage: "plus.circle.fill"
                )
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding()
                .background(Color.blue)
                .clipShape(RoundedRectangle(cornerRadius: 13))
            }

            Button {
                showPairing = true
            } label: {
                    Label("Pair PlayStation", systemImage: "link")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color.green.opacity(0.8))
                        .clipShape(RoundedRectangle(cornerRadius: 13))
            }
        }
        .padding(20)
        .background(cardGradient)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(.white.opacity(0.09), lineWidth: 1)
        }
    }

    // MARK: - Connection Modes

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle("CONNECTION")
            HStack(spacing: 10) {
                modeButton(title: "Local Connection", subtitle: "Same Wi-Fi network", icon: "wifi", mode: "local")
                modeButton(title: "Remote Connection", subtitle: "Over the internet", icon: "globe", mode: "remote")
            }
            Button { startConnection() } label: {
                Label(connectionMode == "remote" ? "Connect Remotely" : "Connect Locally", systemImage: "play.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Color.blue)
                    .clipShape(RoundedRectangle(cornerRadius: 13))
            }
            Text(connectionMode == "remote"
                 ? (isPaired ? "Connect to your paired PS5 through PlayStation Network from anywhere." : "Sign in with PlayStation Network to pair your PS5 for internet play.")
                 : (isPaired ? "PS5 registration is saved on this iPhone." : "Pair your PS5 before starting Remote Play."))
                .font(.system(size: 12))
                .foregroundStyle(.gray)
        }
        .padding(18)
        .background(.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private func modeButton(title: String, subtitle: String, icon: String, mode: String) -> some View {
        Button { connectionMode = mode } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon).font(.system(size: 19, weight: .semibold))
                Text(title).font(.system(size: 13, weight: .bold)).multilineTextAlignment(.leading)
                Text(subtitle).font(.system(size: 10)).multilineTextAlignment(.leading).foregroundStyle(.white.opacity(0.65))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
            .padding(12)
            .background(connectionMode == mode ? Color.blue.opacity(0.35) : .white.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 13))
            .overlay { RoundedRectangle(cornerRadius: 13).stroke(connectionMode == mode ? Color.blue : .white.opacity(0.08), lineWidth: 1) }
        }
        .buttonStyle(.plain)
    }

    private func startConnection() {
        guard isPaired, !pairedAccountID.isEmpty, !pairedHardwareID.isEmpty else {
            showPairing = true
            return
        }
        if connectionMode == "local" && savedIP.isEmpty {
            notice = "Add or discover your PS5 on the same Wi-Fi network first."
            showNotice = true
            showAddConsole = true
            return
        }
        showPlayer = true
    }

    // MARK: - Discovery

    private var discoveryCard: some View {
        VStack(alignment: .leading, spacing: 15) {
            sectionTitle("AUTOMATIC DISCOVERY")

            Text("Find your PlayStation on the local network.")
                .font(.system(size: 13))
                .foregroundStyle(.gray)

            Button {
                discoverPS5()
            } label: {
                HStack {
                    if isSearching {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                    }

                    Text(isSearching ? "Searching..." : "Find PS5")
                }
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding()
                .background(Color.blue)
                .clipShape(RoundedRectangle(cornerRadius: 13))
            }
            .disabled(isSearching)
        }
        .padding(18)
        .background(.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }


    private var watchPartyCard: some View {
        Button { showWatchParty = true } label: {
            HStack(spacing: 14) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(Color.blue.opacity(0.85), in: RoundedRectangle(cornerRadius: 15))
                VStack(alignment: .leading, spacing: 4) {
                    Text("WATCH PARTY").font(.system(size: 14, weight: .bold)).tracking(1).foregroundStyle(.white)
                    Text("Watch gameplay together with live chat").font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.white.opacity(0.65))
            }
            .padding(16)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 17))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Discovered Console

    private var discoveredConsoleCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("PLAYSTATION FOUND", systemImage: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.green)

            Text(consoleName)
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(.white)

            detailRow("IP ADDRESS", savedIP)
            detailRow("HOST ID", hostID)

            Button {
                connectionStatus = "Console saved: \(savedIP)"
                showPairing = true
            } label: {
                Label("Pair PlayStation", systemImage: "link")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Color.green.opacity(0.8))
                    .clipShape(RoundedRectangle(cornerRadius: 13))
            }
        }
        .padding(18)
        .background(.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.gray)

            Text(value.isEmpty ? "Unavailable" : value)
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .textSelection(.enabled)
        }
    }

    // MARK: - Quick Access

    private func quickCard(
        icon: String,
        title: String,
        subtitle: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Image(systemName: icon)
                .font(.system(size: 23))
                .foregroundStyle(.blue)

            Text(title)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)

            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.gray)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(17)
        .background(.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 17))
    }

    // MARK: - Manual Console Sheet

    private var addConsoleSheet: some View {
        NavigationStack {
            ZStack {
                background.ignoresSafeArea()

                VStack(alignment: .leading, spacing: 20) {
                    Text("Add your PlayStation")
                        .font(.system(size: 25, weight: .bold))
                        .foregroundStyle(.white)

                    Text("Enter the local IP address of your PS5.")
                        .font(.system(size: 14))
                        .foregroundStyle(.gray)

                    TextField("Example: 192.168.0.115", text: $consoleIP)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(16)
                        .background(.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 12))

                    Button {
                        let value = consoleIP.trimmingCharacters(
                            in: .whitespacesAndNewlines
                        )

                        guard !value.isEmpty else { return }

                        guard isValidIPv4(value) else {
                            connectionStatus = "Enter a valid IPv4 address"
                            return
                        }
                        savedIP = value
                        consoleName = "My PlayStation 5"
                        hostID = ""
                        pairedHardwareID = ""
                        isPaired = false
                        persistConsole()
                        discovered = false
                        connectionStatus = "Console saved manually"
                        showAddConsole = false
                    } label: {
                        Text("Save Console")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color.blue)
                            .clipShape(RoundedRectangle(cornerRadius: 13))
                    }

                    Spacer()
                }
                .padding(24)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") {
                        showAddConsole = false
                    }
                    .foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Styling

    private var cardGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.12, green: 0.20, blue: 0.42),
                Color(red: 0.07, green: 0.09, blue: 0.18)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var statusColor: Color {
        if discovered {
            return .green
        }

        if connectionStatus.contains("No console") ||
            connectionStatus.contains("Error") {
            return .red
        }

        return .orange
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .bold))
            .tracking(2)
            .foregroundStyle(.gray)
    }

    // MARK: - PS5 Discovery

    private func isValidIPv4(_ value: String) -> Bool {
        var address = in_addr()
        return value.withCString { inet_pton(AF_INET, $0, &address) } == 1
    }

    private func persistConsole() {
        UserDefaults.standard.set(savedIP, forKey: "nyxian.savedConsoleIP")
        UserDefaults.standard.set(consoleName, forKey: "nyxian.savedConsoleName")
        UserDefaults.standard.set(hostID, forKey: "nyxian.savedHostID")
    }

    private func discoverPS5() {
        guard !isSearching else { return }

        isSearching = true
        discovered = false
        connectionStatus = "Searching local network..."

        DispatchQueue.global(qos: .userInitiated).async {
            let result = String(cString: nyxian_discover_ps5())

            DispatchQueue.main.async {
                isSearching = false

                if result.hasPrefix("FOUND\n") {
                    let lines = result.components(separatedBy: "\n")
                    var values: [String: String] = [:]

                    for line in lines.dropFirst() {
                        let parts = line.split(separator: "=", maxSplits: 1)

                        if parts.count == 2 {
                            values[String(parts[0])] = String(parts[1])
                        }
                    }

                    let candidateIP = values["IP"] ?? ""
                    guard isValidIPv4(candidateIP) else {
                        connectionStatus = "Invalid discovery response"
                        return
                    }
                    let candidateName = values["NAME"] ?? "PlayStation 5"
                    let candidateHostID = values["HOST_ID"] ?? ""
                    if savedIP != candidateIP || (!hostID.isEmpty && hostID != candidateHostID) {
                        isPaired = false
                        pairedHardwareID = ""
                    }
                    savedIP = candidateIP
                    consoleName = candidateName
                    hostID = candidateHostID
                    persistConsole()

                    discovered = true

                    connectionStatus = discovered
                        ? "PlayStation discovered"
                        : "Invalid discovery response"

                } else if result == "NO_CONSOLE_FOUND" {
                    connectionStatus = "No console found"

                } else {
                    connectionStatus = result
                }
            }
        }
    }
}
