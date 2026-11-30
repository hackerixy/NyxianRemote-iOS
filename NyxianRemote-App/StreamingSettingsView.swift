import SwiftUI

private struct SavedStreamProfile: Codable, Identifiable {
    var id: UUID = UUID()
    var name: String
    var resolution: Int
    var fps: Int
    var bitrate: Int
    var screenMode: String
    var performance: String
    var decoder: String
}

struct StreamingSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("nyxian.stream.height") private var resolution = 1080
    @AppStorage("nyxian.stream.fps") private var fps = 60
    @AppStorage("nyxian.stream.bitrate") private var bitrate = 10000
    @AppStorage("nyxian.stream.screenMode") private var screenMode = "Native Aspect"
    @AppStorage("nyxian.stream.performance") private var performance = "Balanced"
    @AppStorage("nyxian.stream.decoder") private var decoder = "Hardware (VideoToolbox)"
    @AppStorage("nyxian.stream.audio") private var audioEnabled = true
    @AppStorage("nyxian.stream.reconnect") private var reconnect = true
    @AppStorage("nyxian.stream.controls") private var showControls = true
    @AppStorage("nyxian.stream.opacity") private var controlsOpacity = 0.85
    @AppStorage("nyxian.stream.customProfiles") private var profilesData: Data = Data()
    @State private var profiles: [SavedStreamProfile] = []
    @State private var selectedProfile = "Balanced"
    @State private var profileName = ""

    private let background = Color(red: 0.035, green: 0.045, blue: 0.085)

    var body: some View {
        NavigationStack {
            ZStack {
                background.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        section("STREAM PROFILE")
                        Picker("Profile", selection: $selectedProfile) {
                            Text("Low Latency").tag("Low Latency")
                            Text("Balanced").tag("Balanced")
                            Text("Smooth").tag("Smooth")
                            ForEach(profiles) { profile in
                                Text(profile.name).tag(profile.name)
                            }
                            Text("Custom").tag("Custom")
                        }
                        .pickerStyle(.menu)
                        .tint(.white)
                        .onChange(of: selectedProfile) { applyProfile($0) }

                        section("VIDEO")
                        settingCard {
                            Picker("Resolution", selection: $resolution) {
                                Text("360p").tag(360)
                                Text("540p").tag(540)
                                Text("720p").tag(720)
                                Text("1080p").tag(1080)
                            }
                            .onChange(of: resolution) { _ in selectedProfile = "Custom" }
                            Divider().overlay(.white.opacity(0.12))
                            Picker("Frame rate", selection: $fps) {
                                Text("30 FPS").tag(30)
                                Text("60 FPS").tag(60)
                            }
                            .onChange(of: fps) { _ in selectedProfile = "Custom" }
                            Divider().overlay(.white.opacity(0.12))
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("Bitrate")
                                    Spacer()
                                    Text("\(bitrate / 1000, specifier: "%.1f") Mbps")
                                        .foregroundStyle(.blue)
                                        .monospacedDigit()
                                }
                                Slider(value: Binding(
                                    get: { Double(bitrate) },
                                    set: { bitrate = Int($0); selectedProfile = "Custom" }
                                ), in: 2000...10000, step: 500)
                                HStack {
                                    Text("2 Mbps")
                                    Spacer()
                                    Text("10 Mbps")
                                }
                                .font(.caption2)
                                .foregroundStyle(.gray)
                            }
                        }

                        section("SCREEN")
                        settingCard {
                            Picker("Aspect / scaling", selection: $screenMode) {
                                Text("Fill").tag("Fill")
                                Text("Native Aspect").tag("Native Aspect")
                                Text("Stretch").tag("Stretch")
                            }
                        }

                        section("WI-FI PERFORMANCE")
                        settingCard {
                            Picker("Streaming mode", selection: $performance) {
                                Text("Low Latency").tag("Low Latency")
                                Text("Balanced").tag("Balanced")
                                Text("Smooth").tag("Smooth")
                            }
                            Text(performanceDescription)
                                .font(.caption)
                                .foregroundStyle(.gray)
                        }

                        section("DECODER & AUDIO")
                        settingCard {
                            Picker("Decoder", selection: $decoder) {
                                Text("Auto").tag("Auto")
                                Text("Hardware (VideoToolbox)").tag("Hardware (VideoToolbox)")
                            }
                            Text("Hardware decoding uses Apple's VideoToolbox. Auto currently selects the same hardware decoder.")
                                .font(.caption)
                                .foregroundStyle(.gray)
                            Toggle("Stream audio", isOn: $audioEnabled)
                            Toggle("Reconnect after a drop", isOn: $reconnect)
                        }

                        section("CONTROLS")
                        settingCard {
                            Toggle("Show touch controls", isOn: $showControls)
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("Control opacity")
                                    Spacer()
                                    Text("\(Int(controlsOpacity * 100))%")
                                        .foregroundStyle(.blue)
                                }
                                Slider(value: $controlsOpacity, in: 0.35...1.0, step: 0.05)
                            }
                        }

                        section("CUSTOM PROFILES")
                        settingCard {
                            TextField("Profile name", text: $profileName)
                                .textInputAutocapitalization(.words)
                            Button {
                                saveProfile()
                            } label: {
                                Label("Save current settings as profile", systemImage: "square.and.arrow.down")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            if !profiles.isEmpty {
                                ForEach(profiles) { profile in
                                    HStack {
                                        VStack(alignment: .leading) {
                                            Text(profile.name).foregroundStyle(.white)
                                            Text("\(profile.resolution)p • \(profile.fps) FPS • \(profile.bitrate / 1000) Mbps")
                                                .font(.caption).foregroundStyle(.gray)
                                        }
                                        Spacer()
                                        Button("Load") { selectedProfile = profile.name; applyProfile(profile.name) }
                                        Button(role: .destructive) { deleteProfile(profile) } label: {
                                            Image(systemName: "trash")
                                        }
                                    }
                                }
                            }
                        }

                        Text("Resolution is capped at 1080p, frame rate at 60 FPS and bitrate at 10 Mbps. The PS5 may negotiate a lower stream depending on console support and network conditions.")
                            .font(.caption)
                            .foregroundStyle(.gray)
                    }
                    .padding(20)
                }
            }
            .navigationTitle("Streaming Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.foregroundStyle(.white)
                }
            }
            .onAppear { loadProfiles() }
            .preferredColorScheme(.dark)
        }
    }

    private var performanceDescription: String {
        switch performance {
        case "Low Latency": return "Prioritises a shorter output buffer and responsive controls. May expose stutters on unstable Wi-Fi."
        case "Smooth": return "Allows a larger output buffer to reduce audible gaps and visible pacing changes."
        default: return "A middle ground between responsiveness and playback stability."
        }
    }

    private func applyProfile(_ name: String) {
        switch name {
        case "Low Latency":
            resolution = 720; fps = 60; bitrate = 6000
            performance = "Low Latency"; screenMode = "Native Aspect"
            decoder = "Hardware (VideoToolbox)"
        case "Balanced":
            resolution = 1080; fps = 60; bitrate = 8000
            performance = "Balanced"; screenMode = "Native Aspect"
            decoder = "Hardware (VideoToolbox)"
        case "Smooth":
            resolution = 1080; fps = 60; bitrate = 10000
            performance = "Smooth"; screenMode = "Fill"
            decoder = "Hardware (VideoToolbox)"
        default:
            guard let item = profiles.first(where: { $0.name == name }) else { return }
            resolution = item.resolution; fps = item.fps; bitrate = item.bitrate
            screenMode = item.screenMode; performance = item.performance; decoder = item.decoder
        }
    }

    private func loadProfiles() {
        profiles = (try? JSONDecoder().decode([SavedStreamProfile].self, from: profilesData)) ?? []
    }

    private func saveProfile() {
        let name = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !["Low Latency", "Balanced", "Smooth", "Custom"].contains(name) else { return }
        let item = SavedStreamProfile(name: name, resolution: resolution, fps: fps, bitrate: bitrate, screenMode: screenMode, performance: performance, decoder: decoder)
        profiles.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        profiles.append(item)
        profilesData = (try? JSONEncoder().encode(profiles)) ?? Data()
        selectedProfile = name
        profileName = ""
    }

    private func deleteProfile(_ profile: SavedStreamProfile) {
        profiles.removeAll { $0.id == profile.id }
        profilesData = (try? JSONEncoder().encode(profiles)) ?? Data()
        if selectedProfile == profile.name { selectedProfile = "Custom" }
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .bold)).tracking(2).foregroundStyle(.gray)
    }

    private func settingCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 15, content: content)
            .padding(16)
            .foregroundStyle(.white)
            .tint(.blue)
            .background(.white.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}
