import SwiftUI

private struct SavedStreamProfile: Codable, Identifiable {
    var id: UUID
    var name: String
    var resolution: Int
    var fps: Int
    var bitrate: Int
    var screenMode: String
    var performance: String
    var audioBufferMs: Int
    var audioEnabled: Bool
    var reconnect: Bool
    var showControls: Bool
    var controlsOpacity: Double
    var visualFilter: String
    var pinchZoom: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, resolution, fps, bitrate, screenMode, performance
        case audioBufferMs, audioEnabled, reconnect, showControls
        case controlsOpacity, visualFilter, pinchZoom
    }

    init(
        id: UUID = UUID(), name: String, resolution: Int, fps: Int,
        bitrate: Int, screenMode: String, performance: String,
        audioBufferMs: Int, audioEnabled: Bool, reconnect: Bool,
        showControls: Bool, controlsOpacity: Double, visualFilter: String,
        pinchZoom: Bool
    ) {
        self.id = id
        self.name = name
        self.resolution = resolution
        self.fps = fps
        self.bitrate = bitrate
        self.screenMode = screenMode
        self.performance = performance
        self.audioBufferMs = audioBufferMs
        self.audioEnabled = audioEnabled
        self.reconnect = reconnect
        self.showControls = showControls
        self.controlsOpacity = controlsOpacity
        self.visualFilter = visualFilter
        self.pinchZoom = pinchZoom
    }

    // Backward-compatible decoding keeps profiles created by earlier builds.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try values.decode(String.self, forKey: .name)
        resolution = try values.decodeIfPresent(Int.self, forKey: .resolution) ?? 1080
        fps = try values.decodeIfPresent(Int.self, forKey: .fps) ?? 60
        bitrate = try values.decodeIfPresent(Int.self, forKey: .bitrate) ?? 10000
        screenMode = try values.decodeIfPresent(String.self, forKey: .screenMode) ?? "Native Aspect"
        performance = try values.decodeIfPresent(String.self, forKey: .performance) ?? "Balanced"
        audioBufferMs = try values.decodeIfPresent(Int.self, forKey: .audioBufferMs) ?? 20
        audioEnabled = try values.decodeIfPresent(Bool.self, forKey: .audioEnabled) ?? true
        reconnect = try values.decodeIfPresent(Bool.self, forKey: .reconnect) ?? true
        showControls = try values.decodeIfPresent(Bool.self, forKey: .showControls) ?? true
        controlsOpacity = try values.decodeIfPresent(Double.self, forKey: .controlsOpacity) ?? 0.85
        visualFilter = try values.decodeIfPresent(String.self, forKey: .visualFilter) ?? "Original"
        pinchZoom = try values.decodeIfPresent(Bool.self, forKey: .pinchZoom) ?? true
    }
}

struct StreamingSettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @AppStorage("nyxian.stream.height") private var resolution = 1080
    @AppStorage("nyxian.stream.fps") private var fps = 60
    @AppStorage("nyxian.stream.bitrate") private var bitrate = 10000
    @AppStorage("nyxian.stream.screenMode") private var screenMode = "Native Aspect"
    @AppStorage("nyxian.stream.performance") private var performance = "Balanced"
    @AppStorage("nyxian.stream.audio") private var audioEnabled = true
    @AppStorage("nyxian.stream.reconnect") private var reconnect = true
    @AppStorage("nyxian.stream.controls") private var showControls = true
    @AppStorage("nyxian.stream.opacity") private var controlsOpacity = 0.85
    @AppStorage("nyxian.stream.audioBufferMs") private var audioBufferMs = 20
    @AppStorage("nyxian.stream.visualFilter") private var visualFilter = "Original"
    @AppStorage("nyxian.stream.pinchZoom") private var pinchZoom = true
    @AppStorage("nyxian.stream.showStats") private var showStatsOverlay = true
    @AppStorage("nyxian.stream.orientation") private var orientationMode = "Auto"
    @AppStorage("nyxian.stream.displayProfile") private var displayProfile = "Auto"
    @AppStorage("nyxian.stream.customWidth") private var customWidth = 1920
    @AppStorage("nyxian.stream.customHeight") private var customHeight = 1080
    @AppStorage("nyxian.stream.activeProfile") private var selectedProfile = "Balanced"

    @State private var profiles: [SavedStreamProfile] = []
    @State private var profileName = ""
    @State private var profileNotice: String?
    @State private var showProfileNotice = false

    private let profilesKey = "nyxian.stream.customProfiles.v2"
    private let filters = [
        "Original", "Vivid", "Monochrome", "Noir", "Sepia", "Warm",
        "Cool", "Cinema", "Vintage", "Arcade", "Night", "Bright",
        "Soft", "High Contrast", "Emerald", "Crimson"
    ]

    private let background = Color(red: 0.025, green: 0.035, blue: 0.065)

    var body: some View {
        NavigationStack {
            ZStack {
                background.ignoresSafeArea()
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        profileHeader

                        settingsSection("DEVICE DISPLAY", icon: "iphone.gen3") {
                            settingRow("Orientation", detail: "Rotate the player automatically or lock it") {
                                Picker("Orientation", selection: $orientationMode) {
                                    Text("Auto").tag("Auto")
                                    Text("Portrait").tag("Portrait")
                                    Text("Landscape").tag("Landscape")
                                }.labelsHidden().pickerStyle(.menu)
                            }
                            divider
                            settingRow("Display target", detail: "Device pixel reference; iOS keeps the panel's native resolution") {
                                Picker("Display target", selection: $displayProfile) {
                                    Text("Auto").tag("Auto")
                                    Text("iPhone 15 Pro").tag("iPhone 15 Pro")
                                    Text("iPad mini 5").tag("iPad mini 5")
                                    Text("Manual").tag("Manual")
                                }.labelsHidden().pickerStyle(.menu)
                            }
                            if displayProfile == "Manual" {
                                HStack(spacing: 12) {
                                    TextField("Width", value: $customWidth, format: .number)
                                        .keyboardType(.numberPad)
                                        .padding(10)
                                        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                                    Text("×").foregroundStyle(.secondary)
                                    TextField("Height", value: $customHeight, format: .number)
                                        .keyboardType(.numberPad)
                                        .padding(10)
                                        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                            Text("Presets: iPhone 15 Pro 1179 × 2556; iPad mini 5 2048 × 1536. These values label the display target and do not change the physical panel or PS5's encoded stream size.")
                                .font(.caption).foregroundStyle(.secondary)
                        }

                        settingsSection("VIDEO & FRAME RATE", icon: "display") {
                            settingRow("Resolution", detail: "Requested console stream") {
                                Picker("Resolution", selection: $resolution) {
                                    Text("360p").tag(360)
                                    Text("540p").tag(540)
                                    Text("720p").tag(720)
                                    Text("1080p").tag(1080)
                                }.labelsHidden().pickerStyle(.menu)
                            }
                            divider
                            settingRow("Native frame rate", detail: "PS5 stream request") {
                                Picker("Frame rate", selection: $fps) {
                                    Text("30 FPS").tag(30)
                                    Text("60 FPS").tag(60)
                                }.labelsHidden().pickerStyle(.menu)
                            }
                            divider
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text("Video bitrate").font(.system(size: 15, weight: .semibold))
                                    Spacer()
                                    Text(String(format: "%.1f Mbps", Double(bitrate) / 1000.0))
                                        .font(.system(size: 15, weight: .bold, design: .rounded))
                                        .foregroundStyle(.cyan).monospacedDigit()
                                }
                                Slider(value: Binding(
                                    get: { Double(bitrate) },
                                    set: { bitrate = Int($0.rounded()) }
                                ), in: 2000...100000, step: 1000)
                                HStack {
                                    Text("2 Mbps")
                                    Spacer()
                                    Text("100 Mbps")
                                }.font(.caption2).foregroundStyle(.secondary)
                                Text("100 Mbps is the request ceiling exposed by the bundled Chiaki-ng API. The PS5 may negotiate a lower rate.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }

                        settingsSection("DISPLAY", icon: "aspectratio") {
                            settingRow("Screen scaling", detail: "How the stream fits your display") {
                                Picker("Screen scaling", selection: $screenMode) {
                                    Text("Fit").tag("Native Aspect")
                                    Text("Fill").tag("Fill")
                                    Text("Stretch").tag("Stretch")
                                }.labelsHidden().pickerStyle(.menu)
                            }
                            divider
                            settingRow("Pinch to zoom", detail: "Pinch and drag to crop or reposition") {
                                Toggle("Pinch to zoom", isOn: $pinchZoom).labelsHidden()
                            }
                            divider
                            settingRow("Visual filter", detail: "16 real-time display looks") {
                                Picker("Visual filter", selection: $visualFilter) {
                                    ForEach(filters, id: \.self) { Text($0).tag($0) }
                                }.labelsHidden().pickerStyle(.menu)
                            }
                            Text("Filters affect the displayed image only; they do not change the PS5's rendered game output.")
                                .font(.caption).foregroundStyle(.secondary)
                        }

                        settingsSection("NETWORK & LATENCY", icon: "wifi") {
                            Picker("Network profile", selection: $performance) {
                                Text("Low Latency").tag("Low Latency")
                                Text("Balanced").tag("Balanced")
                                Text("Smooth").tag("Smooth")
                            }.pickerStyle(.segmented)
                            Text(performanceDescription)
                                .font(.caption).foregroundStyle(.secondary)
                            divider
                            Toggle("Reconnect after a stream drop", isOn: $reconnect)
                            unavailableFeature(
                                "Forward Error Correction (FEC)",
                                detail: "The current bundled Chiaki-ng session API does not expose an FEC control. No inactive switch is shown as enabled."
                            )
                        }

                        settingsSection("DECODING & AUDIO", icon: "waveform") {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: "cpu").font(.title3).foregroundStyle(.cyan)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Apple VideoToolbox").font(.system(size: 15, weight: .semibold))
                                    Text("Hardware H.264 decoding is the active video path. Auto and Hardware previously selected the same decoder, so the duplicate selector has been removed.")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            divider
                            Toggle("Stream audio", isOn: $audioEnabled)
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("Audio output buffer")
                                    Spacer()
                                    Text("\(audioBufferMs) ms").foregroundStyle(.cyan).monospacedDigit()
                                }
                                Slider(value: Binding(
                                    get: { Double(audioBufferMs) },
                                    set: { audioBufferMs = Int($0.rounded()) }
                                ), in: 5...100, step: 5)
                                Text("Lower values can reduce buffering but may cause crackles on busy devices or unstable connections.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }

                        settingsSection("CONTROLLERS", icon: "gamecontroller") {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: "gamecontroller.fill").font(.title3).foregroundStyle(.cyan)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Touch + iOS GameController").font(.system(size: 15, weight: .semibold))
                                    Text("On-screen controls and standard extended-gamepad input are mapped. DualSense adaptive-trigger resistance, streamed haptics and gyro forwarding are not implemented in this build.")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            divider
                            Toggle("Show touch controls", isOn: $showControls)
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("Touch control opacity")
                                    Spacer()
                                    Text("\(Int(controlsOpacity * 100))%").foregroundStyle(.cyan)
                                }
                                Slider(value: $controlsOpacity, in: 0.35...1.0, step: 0.05)
                            }
                        }

                        settingsSection("IN-STREAM HUD", icon: "chart.bar.xaxis") {
                            Toggle("Show performance overlay", isOn: $showStatsOverlay)
                            Text("Displays live RTT, measured video throughput, presented FPS, decoded frame dimensions and packet loss when the Chiaki-ng session reports them.")
                                .font(.caption).foregroundStyle(.secondary)
                        }

                        settingsSection("EXPERIMENTAL DISPLAY", icon: "sparkles") {
                            unavailableFeature(
                                "90 / 120 FPS frame generation",
                                detail: "The console stream is capped at native 60 FPS by the current API. Motion-interpolated frames require a separate Metal/Vision pipeline and are not generated by this build."
                            )
                            divider
                            unavailableFeature(
                                "HDR10 / Dolby Vision",
                                detail: "The current H.264 VideoToolbox path is SDR. HDR metadata and an HDR-capable decode/render pipeline are not wired up."
                            )
                            divider
                            unavailableFeature(
                                "Live 2D-to-3D conversion",
                                detail: "SBS, TriOviz and anaglyph output are not available in the current renderer."
                            )
                            divider
                            unavailableFeature(
                                "4K output",
                                detail: "The current PS5 H.264 stream request is limited to 1080p. High-quality display interpolation scales the image to the available view; it is not a native 4K stream."
                            )
                        }

                        profileManager

                        Text("Settings are stored on this iPhone. Stream changes apply the next time you connect; disconnect and reconnect after changing stream parameters.")
                            .font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, 2)
                    }
                    .padding(20)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack {
                    Text("Streaming").font(.system(size: 19, weight: .bold))
                    Spacer()
                    Button("Done") { dismiss() }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.cyan)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(background)
            }
            .onAppear(perform: loadProfiles)
            .onChange(of: selectedProfile) { applyProfile($0) }
            .onChange(of: displayProfile) { value in
                switch value {
                case "iPhone 15 Pro": customWidth = 1179; customHeight = 2556
                case "iPad mini 5": customWidth = 2048; customHeight = 1536
                case "Auto": break
                default: break
                }
            }
            .alert("Stream profile", isPresented: $showProfileNotice) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(profileNotice ?? "")
            }
            .preferredColorScheme(.dark)
        }
    }

    private var profileHeader: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("STREAM PRESET").font(.system(size: 10, weight: .bold)).tracking(2).foregroundStyle(.white.opacity(0.65))
                    Text(selectedProfile).font(.system(size: 23, weight: .bold, design: .rounded)).foregroundStyle(.white)
                }
                Spacer()
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            }
            Picker("Active profile", selection: $selectedProfile) {
                Text("Low Latency").tag("Low Latency")
                Text("Balanced").tag("Balanced")
                Text("Smooth").tag("Smooth")
                ForEach(profiles) { profile in Text(profile.name).tag(profile.name) }
                Text("Custom").tag("Custom")
            }
            .pickerStyle(.menu)
            .tint(.white)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 8) {
                presetChip("Low Latency")
                presetChip("Balanced")
                presetChip("Smooth")
            }
            Text("Choose a preset here, or save your own below.")
                .font(.caption).foregroundStyle(.white.opacity(0.65))
        }
        .padding(18)
        .background(
            LinearGradient(
                colors: [Color(red: 0.10, green: 0.28, blue: 0.55), Color(red: 0.06, green: 0.09, blue: 0.18)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 20)
        )
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.12), lineWidth: 1))
    }

    private var profileManager: some View {
        settingsSection("CUSTOM PROFILES", icon: "square.stack.3d.up") {
            TextField("Name this profile", text: $profileName)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .padding(12)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            Button(action: saveProfile) {
                Label("Save current settings", systemImage: "square.and.arrow.down.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(13)
                    .background(Color.blue, in: RoundedRectangle(cornerRadius: 11))
            }.buttonStyle(.plain)

            if profiles.isEmpty {
                Text("Your saved profiles will appear here.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(profiles) { profile in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(profile.name).font(.system(size: 14, weight: .semibold))
                            Text("\(profile.resolution)p • \(profile.fps) FPS • \(profile.bitrate / 1000) Mbps")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Load") { selectedProfile = profile.name; applyProfile(profile.name) }
                            .font(.caption.weight(.semibold))
                        Button(role: .destructive) { deleteProfile(profile) } label: {
                            Image(systemName: "trash").font(.caption)
                        }
                    }
                    .padding(.vertical, 5)
                }
            }
        }
    }

    private var performanceDescription: String {
        switch performance {
        case "Low Latency": return "Uses a shorter audio output buffer to favour responsiveness. A weak Wi-Fi link may stutter."
        case "Smooth": return "Uses a larger audio output buffer to favour steady playback over minimum delay."
        default: return "Balances responsiveness and playback stability."
        }
    }

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.10)).frame(height: 1)
    }

    private func presetChip(_ name: String) -> some View {
        Button(name) { selectedProfile = name; applyProfile(name) }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(selectedProfile == name ? Color.cyan.opacity(0.28) : .white.opacity(0.10), in: Capsule())
            .buttonStyle(.plain)
    }

    private func settingsSection<Content: View>(
        _ title: String, icon: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.system(size: 11, weight: .bold)).tracking(1.4)
                .foregroundStyle(.white.opacity(0.72))
            VStack(alignment: .leading, spacing: 14, content: content)
                .padding(16)
                .foregroundStyle(.white)
                .tint(.cyan)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.07), lineWidth: 1))
        }
    }

    private func settingRow<Control: View>(
        _ title: String, detail: String, @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            control()
        }
    }

    private func unavailableFeature(_ title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.circle").foregroundStyle(.orange).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .opacity(0.9)
    }

    private func applyProfile(_ name: String) {
        switch name {
        case "Low Latency":
            resolution = 720; fps = 60; bitrate = 12000
            performance = "Low Latency"; screenMode = "Native Aspect"
            audioBufferMs = 5; visualFilter = "Original"; pinchZoom = true
        case "Balanced":
            resolution = 1080; fps = 60; bitrate = 20000
            performance = "Balanced"; screenMode = "Native Aspect"
            audioBufferMs = 20; visualFilter = "Original"; pinchZoom = true
        case "Smooth":
            resolution = 1080; fps = 60; bitrate = 40000
            performance = "Smooth"; screenMode = "Fill"
            audioBufferMs = 40; visualFilter = "Vivid"; pinchZoom = true
        case "Custom":
            break
        default:
            guard let profile = profiles.first(where: { $0.name == name }) else { return }
            resolution = profile.resolution; fps = profile.fps; bitrate = profile.bitrate
            screenMode = profile.screenMode; performance = profile.performance
            audioBufferMs = profile.audioBufferMs; audioEnabled = profile.audioEnabled
            reconnect = profile.reconnect; showControls = profile.showControls
            controlsOpacity = profile.controlsOpacity; visualFilter = profile.visualFilter
            pinchZoom = profile.pinchZoom
        }
    }

    private func loadProfiles() {
        let legacyKey = "nyxian.stream.customProfiles"
        guard let data = UserDefaults.standard.data(forKey: profilesKey)
                ?? UserDefaults.standard.data(forKey: legacyKey) else {
            profiles = []
            return
        }
        do {
            profiles = try JSONDecoder().decode([SavedStreamProfile].self, from: data)
            // Migrate profiles from the first settings implementation.
            if UserDefaults.standard.data(forKey: profilesKey) == nil {
                UserDefaults.standard.set(try JSONEncoder().encode(profiles), forKey: profilesKey)
            }
        } catch {
            profiles = []
            profileNotice = "Saved profiles could not be read. Your current stream settings are unchanged."
            showProfileNotice = true
        }
    }

    private func saveProfile() {
        let name = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            showNotice("Enter a profile name first.")
            return
        }
        guard !["Low Latency", "Balanced", "Smooth", "Custom"].contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
            showNotice("That name is reserved for a built-in preset.")
            return
        }
        let item = SavedStreamProfile(
            name: name, resolution: resolution, fps: fps, bitrate: bitrate,
            screenMode: screenMode, performance: performance,
            audioBufferMs: audioBufferMs, audioEnabled: audioEnabled,
            reconnect: reconnect, showControls: showControls,
            controlsOpacity: controlsOpacity, visualFilter: visualFilter,
            pinchZoom: pinchZoom
        )
        if let index = profiles.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            profiles[index] = item
        } else {
            profiles.append(item)
        }
        do {
            let data = try JSONEncoder().encode(profiles)
            UserDefaults.standard.set(data, forKey: profilesKey)
            UserDefaults.standard.set(name, forKey: "nyxian.stream.activeProfile")
            UserDefaults.standard.synchronize()
            selectedProfile = name
            profileName = ""
            showNotice("“\(name)” was saved on this iPhone.")
        } catch {
            showNotice("Could not encode this profile: \(error.localizedDescription)")
        }
    }

    private func deleteProfile(_ profile: SavedStreamProfile) {
        profiles.removeAll { $0.id == profile.id }
        do {
            let data = try JSONEncoder().encode(profiles)
            UserDefaults.standard.set(data, forKey: profilesKey)
            if selectedProfile == profile.name { selectedProfile = "Custom" }
        } catch {
            showNotice("Could not update saved profiles.")
        }
    }

    private func showNotice(_ message: String) {
        profileNotice = message
        showProfileNotice = true
    }
}
