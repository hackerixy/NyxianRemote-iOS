import SwiftUI
import Darwin

@_silgen_name("nyxian_discover_ps5")
private func nyxian_discover_ps5() -> UnsafePointer<CChar>

struct ContentView: View {
    @State private var showAddConsole = false
    @State private var showPairing = false

    @State private var consoleIP = ""
    @State private var savedIP = UserDefaults.standard.string(forKey: "nyxian.savedConsoleIP") ?? ""
    @State private var consoleName = UserDefaults.standard.string(forKey: "nyxian.savedConsoleName") ?? "My PlayStation 5"
    @State private var hostID = UserDefaults.standard.string(forKey: "nyxian.savedHostID") ?? ""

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
                        discoveryCard

                        if discovered {
                            discoveredConsoleCard
                        }

                        VStack(alignment: .leading, spacing: 14) {
                            sectionTitle("QUICK ACCESS")

                            HStack(spacing: 12) {
                                quickCard(
                                    icon: "gamecontroller.fill",
                                    title: "Controller",
                                    subtitle: "Coming soon"
                                )

                                quickCard(
                                    icon: "slider.horizontal.3",
                                    title: "Settings",
                                    subtitle: "Coming soon"
                                )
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
                            Text("Discovery is available. Pairing and streaming engine integration is not yet included in this build.")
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

            .sheet(isPresented: $showAddConsole) {
                addConsoleSheet
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
            }

            .sheet(isPresented: $showPairing) {
                PairingView(
                    consoleName: consoleName,
                    consoleIP: savedIP
                )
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

                Text(savedIP.isEmpty ? "NOT ADDED" : "SAVED")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(savedIP.isEmpty ? .orange : .green)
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
                savedIP.isEmpty
                ? "Find your PS5 or add it manually."
                : "IP address: \(savedIP)"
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

            if !savedIP.isEmpty {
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
        }
        .padding(20)
        .background(cardGradient)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .stroke(.white.opacity(0.09), lineWidth: 1)
        }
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
                    savedIP = candidateIP
                    consoleName = values["NAME"] ?? "PlayStation 5"
                    hostID = values["HOST_ID"] ?? ""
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
