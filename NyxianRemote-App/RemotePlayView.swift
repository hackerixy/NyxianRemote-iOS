import SwiftUI
import Combine
import UIKit
import GameController

struct RemotePlayView: View {
    let consoleName: String
    let consoleIP: String
    let accountID: String
    let hardwareID: String
    let connectionMode: String

    @Environment(\.dismiss) private var dismiss
    @AppStorage("nyxian.stream.height") private var resolution = 1080
    @AppStorage("nyxian.stream.fps") private var fps = 60
    @AppStorage("nyxian.stream.bitrate") private var bitrate = 10000
    @AppStorage("nyxian.stream.screenMode") private var screenMode = "Native Aspect"
    @AppStorage("nyxian.stream.performance") private var performance = "Balanced"
    @AppStorage("nyxian.stream.controls") private var showControls = true
    @AppStorage("nyxian.stream.audio") private var audioEnabled = true
    @AppStorage("nyxian.stream.reconnect") private var reconnect = true
    @AppStorage("nyxian.stream.opacity") private var controlsOpacity = 0.85
    @AppStorage("nyxian.stream.audioBufferMs") private var audioBufferMs = 20
    @AppStorage("nyxian.stream.visualFilter") private var visualFilter = "Original"
    @AppStorage("nyxian.stream.pinchZoom") private var pinchZoom = true
    @AppStorage("nyxian.stream.showStats") private var showStatsOverlay = true
    @AppStorage("nyxian.stream.orientation") private var orientationMode = "Auto"
    @AppStorage("nyxian.stream.displayProfile") private var displayProfile = "Auto"
    @AppStorage("nyxian.stream.customWidth") private var customWidth = 1920
    @AppStorage("nyxian.stream.customHeight") private var customHeight = 1080

    @State private var status = "Starting Remote Play…"
    @State private var frame: UIImage?
    @State private var heldButtons: UInt32 = 0
    @State private var l2: UInt8 = 0
    @State private var r2: UInt8 = 0
    @State private var leftX: Int16 = 0
    @State private var leftY: Int16 = 0
    @State private var rightX: Int16 = 0
    @State private var rightY: Int16 = 0
    @State private var didStart = false
    @State private var gameControllerConfigured = false
    @State private var controllerName = ""
    @State private var zoomScale: CGFloat = 1
    @State private var zoomBaseScale: CGFloat = 1
    @State private var zoomOffset: CGSize = .zero
    @State private var hudVisible = true
    @State private var hudGeneration = 0
    @State private var rttText = "—"
    @State private var speedText = "—"
    @State private var fpsText = "—"
    @State private var lossText = "—"
    @State private var showWatchPartySheet = false

    private let filters = [
        "Original", "Vivid", "Monochrome", "Noir", "Sepia", "Warm",
        "Cool", "Cinema", "Vintage", "Arcade", "Night", "Bright",
        "Soft", "High Contrast", "Emerald", "Crimson"
    ]
    private let frameTimer = Timer.publish(every: 1.0 / 60.0, on: .main, in: .common).autoconnect()

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.ignoresSafeArea()

                if let frame {
                    renderedFrame(frame, size: proxy.size)
                        .scaleEffect(zoomScale)
                        .offset(zoomOffset)
                        .contentShape(Rectangle())
                        .onTapGesture { revealHUD() }
                        .simultaneousGesture(
                            MagnificationGesture()
                                .onChanged { value in
                                    guard pinchZoom else { return }
                                    zoomScale = min(max(zoomBaseScale * value, 1), 3)
                                    if zoomScale == 1 { zoomOffset = .zero; zoomBaseScale = 1 }
                                }
                                .onEnded { _ in
                                    zoomBaseScale = zoomScale
                                    if zoomScale <= 1 { zoomOffset = .zero; zoomBaseScale = 1 }
                                }
                        )
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 8)
                                .onChanged { value in
                                    guard pinchZoom && zoomScale > 1 else { return }
                                    zoomOffset = CGSize(width: value.translation.width, height: value.translation.height)
                                }
                        )
                } else {
                    VStack(spacing: 12) {
                        ProgressView().tint(.white)
                        Text(status).foregroundStyle(.white).multilineTextAlignment(.center)
                        Text(consoleIP).font(.caption).foregroundStyle(.gray)
                    }
                }

                if WatchPartyService.shared.isHost && WatchPartyService.shared.isBroadcasting {
                    WatchPartyFloatingChatOverlay()
                        .zIndex(20)
                }

                if hudVisible {
                    Button(action: sendPSButton) {
                        Image(systemName: "playstation.logo")
                            .font(.system(size: 25, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 62, height: 62)
                            .background(.black.opacity(0.55), in: Circle())
                            .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("PS button")
                    .transition(.opacity)
                }

                VStack(spacing: 10) {
                    if hudVisible {
                        topHUD
                        if showStatsOverlay { statsOverlay }
                    }

                    Spacer(minLength: 0)

                    if showControls {
                        controllerOverlay
                            .padding(.horizontal, 12)
                            .padding(.bottom, 18)
                            .opacity(controlsOpacity)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 4)
            }
            .ignoresSafeArea()
        }
        .onAppear {
            applyOrientation()
            startStream()
            revealHUD()
            WatchPartyRTC.shared.onRemoteControllerState = { buttons, l2, r2, lx, ly, rx, ry in
                guard WatchPartyService.shared.isHost else { return }
                if WatchPartyRTC.shared.activeControlMode == "coop" {
                    nyxian_send_controller_state_for_seat(1, buttons, l2, r2, lx, ly, rx, ry)
                } else {
                    nyxian_send_controller_state(buttons, l2, r2, lx, ly, rx, ry)
                }
            }
        }
        .onDisappear {
            WatchPartyRTC.shared.revokeController()
            WatchPartyRTC.shared.onRemoteControllerState = nil
        }
        .onChange(of: orientationMode) { _ in applyOrientation() }
        .sheet(isPresented: $showWatchPartySheet) {
            WatchPartyLobbyView(mode: .host)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .onReceive(frameTimer) { _ in
            if let latest = nyxian_copy_latest_frame_image() {
                frame = latest
                if WatchPartyService.shared.isBroadcasting {
                    WatchPartyRTC.shared.publishFrame(latest)
                    if !WatchPartyRTC.shared.isConnected {
                        Task { await WatchPartyService.shared.publishFrame(latest) }
                    }
                }
            }
            let latestStatus = String(cString: nyxian_stream_status())
            if !latestStatus.isEmpty { status = latestStatus }
            updateStatistics()

            if !gameControllerConfigured, let controller = GCController.controllers().first {
                configureGameController(controller)
            } else if GCController.controllers().isEmpty && gameControllerConfigured {
                gameControllerConfigured = false
                controllerName = ""
                heldButtons = 0; l2 = 0; r2 = 0
                leftX = 0; leftY = 0; rightX = 0; rightY = 0
                sendInput()
            }
        }
        .onDisappear {
            applyOrientation(mode: "Auto")
            Task { await WatchPartyService.shared.stopBroadcast(); WatchPartyRTC.shared.disconnect() }
            if didStart {
                didStart = false
                DispatchQueue.global(qos: .userInitiated).async {
                    nyxian_stop_stream()
                }
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
    }

    private var topHUD: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(consoleName).font(.system(size: 14, weight: .bold))
                    Text(status).font(.system(size: 10)).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
                }
                Spacer(minLength: 4)

                hudButton(showControls ? "gamecontroller.fill" : "gamecontroller", title: "Toggle touch controls") {
                    showControls.toggle()
                    if !showControls { releaseTouchInputs() }
                }
                hudButton(showStatsOverlay ? "chart.bar.fill" : "chart.bar", title: "Toggle performance statistics") {
                    showStatsOverlay.toggle()
                }

                hudButton("dot.radiowaves.left.and.right", title: "Share gameplay with a Watch Party") {
                    showWatchPartySheet = true
                }

                Menu {
                    ForEach(filters, id: \.self) { filter in
                        Button {
                            visualFilter = filter
                        } label: {
                            if visualFilter == filter {
                                Label(filter, systemImage: "checkmark")
                            } else {
                                Text(filter)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "camera.filters")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.55), in: Circle())
                }

                Menu {
                    Button("Fit / Native aspect") { screenMode = "Native Aspect" }
                    Button("Fill screen") { screenMode = "Fill" }
                    Button("Stretch") { screenMode = "Stretch" }
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.55), in: Circle())
                }

                Menu {
                    Button("Auto rotate") { orientationMode = "Auto" }
                    Button("Portrait") { orientationMode = "Portrait" }
                    Button("Landscape") { orientationMode = "Landscape" }
                } label: {
                    Image(systemName: "rotate")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.55), in: Circle())
                }

                hudButton("xmark", title: "Disconnect") { disconnectStream() }
            }
        }
        .foregroundStyle(.white)
        .padding(8)
        .background(.black.opacity(0.38))
    }

    private var statsOverlay: some View {
        HStack(spacing: 13) {
            statItem("RTT", rttText)
            statItem("BITRATE", String(format: "%.0f Mbps", Double(bitrate) / 1000.0))
            statItem("SPEED", speedText)
            statItem("FPS", fpsText)
            statItem("VIDEO", streamResolution)
            statItem("LOSS", lossText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 10))
        .foregroundStyle(.white)
    }

    private func statItem(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 8, weight: .bold)).foregroundStyle(.white.opacity(0.58))
            Text(value).font(.system(size: 11, weight: .bold, design: .rounded)).monospacedDigit()
        }
    }

    private var streamResolution: String {
        guard let cgImage = frame?.cgImage else { return "\(resolution)p" }
        return "\(cgImage.width)×\(cgImage.height)"
    }

    private func hudButton(_ symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.black.opacity(0.55), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func revealHUD() {
        hudGeneration += 1
        let generation = hudGeneration
        withAnimation(.easeInOut(duration: 0.18)) { hudVisible = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            guard generation == hudGeneration else { return }
            withAnimation(.easeInOut(duration: 0.25)) { hudVisible = false }
        }
    }

    private func updateStatistics() {
        let raw = String(cString: nyxian_stream_statistics())
        guard let data = raw.data(using: .utf8),
              let values = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }

        if let rtt = values["rtt_ms"] as? Double, rtt > 0 {
            rttText = String(format: "%.1f ms", rtt)
        } else { rttText = "—" }

        if let speed = values["speed_mbps"] as? Double, speed > 0 {
            speedText = String(format: "%.1f Mbps", speed)
        } else { speedText = "—" }

        if let measuredFPS = values["fps"] as? Double, measuredFPS > 0 {
            fpsText = String(format: "%.0f", measuredFPS)
        } else { fpsText = "—" }

        if let loss = values["loss_percent"] as? Double, loss >= 0 {
            lossText = String(format: "%.1f%%", loss)
        } else { lossText = "—" }
    }

    @ViewBuilder
    private func renderedFrame(_ frame: UIImage, size: CGSize) -> some View {
        let base = Image(uiImage: frame).resizable().interpolation(.high)
        let image = filteredImage(base)
        if screenMode == "Stretch" {
            image.frame(width: size.width, height: size.height).clipped()
        } else {
            image
                .aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                .frame(width: size.width, height: size.height)
                .clipped()
        }
    }

    private func filteredImage(_ image: Image) -> AnyView {
        switch visualFilter {
        case "Vivid": return AnyView(image.saturation(1.55).contrast(1.12).brightness(0.02))
        case "Monochrome": return AnyView(image.saturation(0).contrast(1.05))
        case "Noir": return AnyView(image.saturation(0).contrast(1.55))
        case "Sepia": return AnyView(image.saturation(0.55).colorMultiply(Color(red: 1, green: 0.83, blue: 0.62)).contrast(1.08))
        case "Vintage": return AnyView(image.saturation(0.55).colorMultiply(Color(red: 1, green: 0.83, blue: 0.62)).contrast(0.9))
        case "Warm": return AnyView(image.colorMultiply(Color(red: 1, green: 0.94, blue: 0.82)).saturation(1.12))
        case "Cool": return AnyView(image.colorMultiply(Color(red: 0.84, green: 0.92, blue: 1)).saturation(1.08))
        case "Cinema": return AnyView(image.contrast(1.2).saturation(0.82).brightness(-0.025))
        case "Arcade": return AnyView(image.saturation(1.8).contrast(1.3).brightness(0.015))
        case "Night": return AnyView(image.brightness(-0.08).contrast(1.12).colorMultiply(Color(red: 0.82, green: 0.9, blue: 1)))
        case "Bright": return AnyView(image.brightness(0.08).contrast(1.04).saturation(1.08))
        case "Soft": return AnyView(image.saturation(0.85).contrast(0.88).brightness(0.025))
        case "High Contrast": return AnyView(image.contrast(1.45).saturation(1.12))
        case "Emerald": return AnyView(image.colorMultiply(Color(red: 0.82, green: 1, blue: 0.88)).saturation(1.15))
        case "Crimson": return AnyView(image.colorMultiply(Color(red: 1, green: 0.82, blue: 0.84)).saturation(1.18))
        default: return AnyView(image)
        }
    }

    private var controllerOverlay: some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(spacing: 6) {
                AnalogStickPad(title: "L") { x, y in leftX = x; leftY = y; sendInput() }
                controlButton("▲", bit: 1 << 6)
                HStack(spacing: 5) {
                    controlButton("◀", bit: 1 << 4)
                    controlButton("▼", bit: 1 << 7)
                    controlButton("▶", bit: 1 << 5)
                }
                HStack(spacing: 6) {
                    controlButton("L1", bit: 1 << 8)
                    triggerButton("L2", left: true)
                }
            }

            Spacer(minLength: 0)

            VStack(spacing: 6) {
                AnalogStickPad(title: "R") { x, y in rightX = x; rightY = y; sendInput() }
                HStack(spacing: 6) {
                    controlButton("△", bit: 1 << 3)
                    controlButton("□", bit: 1 << 2)
                }
                HStack(spacing: 6) {
                    controlButton("×", bit: 1 << 0)
                    controlButton("○", bit: 1 << 1)
                }
                HStack(spacing: 6) {
                    triggerButton("R2", left: false)
                    controlButton("R1", bit: 1 << 9)
                }
                HStack(spacing: 5) {
                    controlButton("OPT", bit: 1 << 12)
                    controlButton("PAD", bit: 1 << 14)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func controlButton(_ title: String, bit: UInt32) -> some View {
        Text(title)
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 42, height: 42)
            .background(.black.opacity(0.42), in: Circle())
            .overlay(Circle().stroke(.white.opacity(0.16), lineWidth: 1))
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in setButton(bit, pressed: true) }
                    .onEnded { _ in setButton(bit, pressed: false) }
            )
    }

    private func triggerButton(_ title: String, left: Bool) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 42, height: 34)
            .background(.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(.white.opacity(0.16), lineWidth: 1))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if left { l2 = 255 } else { r2 = 255 }
                        sendInput()
                    }
                    .onEnded { _ in
                        if left { l2 = 0 } else { r2 = 0 }
                        sendInput()
                    }
            )
    }

    private func setButton(_ bit: UInt32, pressed: Bool) {
        if pressed { heldButtons |= bit } else { heldButtons &= ~bit }
        sendInput()
    }

    private func sendPSButton() {
        heldButtons |= 1 << 15
        sendInput()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            heldButtons &= ~(1 << 15)
            sendInput()
        }
    }

    private func releaseTouchInputs() {
        heldButtons = 0
        l2 = 0; r2 = 0
        leftX = 0; leftY = 0; rightX = 0; rightY = 0
        sendInput()
    }

    private func sendInput() {
        // During an approved handoff, Player 1 belongs exclusively to the guest.
        if WatchPartyService.shared.isHost && WatchPartyRTC.shared.guestHasControl && WatchPartyRTC.shared.activeControlMode == "handoff" { return }
        nyxian_send_controller_state(heldButtons, l2, r2, leftX, leftY, rightX, rightY)
    }

    private func configureGameController(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        gameControllerConfigured = true
        controllerName = controller.vendorName ?? "Game Controller"
        pad.valueChangedHandler = { gamepad, _ in
            var mask: UInt32 = 0
            if gamepad.buttonA.isPressed { mask |= 1 << 0 }
            if gamepad.buttonB.isPressed { mask |= 1 << 1 }
            if gamepad.buttonX.isPressed { mask |= 1 << 2 }
            if gamepad.buttonY.isPressed { mask |= 1 << 3 }
            if gamepad.dpad.left.isPressed { mask |= 1 << 4 }
            if gamepad.dpad.right.isPressed { mask |= 1 << 5 }
            if gamepad.dpad.up.isPressed { mask |= 1 << 6 }
            if gamepad.dpad.down.isPressed { mask |= 1 << 7 }
            if gamepad.leftShoulder.isPressed { mask |= 1 << 8 }
            if gamepad.rightShoulder.isPressed { mask |= 1 << 9 }
            if gamepad.buttonMenu.isPressed { mask |= 1 << 12 }
            let lx = Int16(max(-1, min(1, gamepad.leftThumbstick.xAxis.value)) * 32767)
            let ly = Int16(max(-1, min(1, -gamepad.leftThumbstick.yAxis.value)) * 32767)
            let rx = Int16(max(-1, min(1, gamepad.rightThumbstick.xAxis.value)) * 32767)
            let ry = Int16(max(-1, min(1, -gamepad.rightThumbstick.yAxis.value)) * 32767)
            let leftTrigger = UInt8(max(0, min(255, Int(gamepad.leftTrigger.value * 255))))
            let rightTrigger = UInt8(max(0, min(255, Int(gamepad.rightTrigger.value * 255))))
            DispatchQueue.main.async {
                heldButtons = mask
                leftX = lx; leftY = ly; rightX = rx; rightY = ry
                l2 = leftTrigger; r2 = rightTrigger
                sendInput()
            }
        }
    }

    private func applyOrientation(mode: String? = nil) {
        let selected = mode ?? orientationMode
        let mask: UIInterfaceOrientationMask
        switch selected {
        case "Portrait": mask = .portrait
        case "Landscape": mask = .landscape
        default: mask = .allButUpsideDown
        }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        if #available(iOS 16.0, *) {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        }
    }

    private func disconnectStream() {
        guard didStart else { dismiss(); return }
        didStart = false
        status = "Disconnecting…"
        DispatchQueue.global(qos: .userInitiated).async {
            nyxian_stop_stream()
            DispatchQueue.main.async { dismiss() }
        }
    }

    private func startStream() {
        guard !didStart else { return }
        GCController.startWirelessControllerDiscovery(completionHandler: nil)
        guard !accountID.isEmpty, !hardwareID.isEmpty else {
            status = "Pair this PS5 again to save its account and hardware IDs."
            return
        }
        didStart = true
        let buffer = UInt32(min(max(audioBufferMs, 5), 100))
        DispatchQueue.global(qos: .userInitiated).async {
            let result = accountID.withCString { account in
                hardwareID.withCString { hardware in
                    nyxian_start_local_stream(account, hardware, UInt32(resolution), UInt32(fps), UInt32(bitrate), buffer, audioEnabled ? 1 : 0, reconnect ? 1 : 0, connectionMode == "remote" ? 1 : 0)
                }
            }
            let message = String(cString: result)
            DispatchQueue.main.async {
                if let data = message.data(using: .utf8),
                   let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    status = json["message"] as? String ?? message
                    if (json["success"] as? Bool) != true { didStart = false }
                } else {
                    status = message
                    didStart = false
                }
            }
        }
    }
}

private struct AnalogStickPad: View {
    let title: String
    let onMove: (Int16, Int16) -> Void
    @State private var offset = CGSize.zero

    var body: some View {
        GeometryReader { geometry in
            let radius = min(geometry.size.width, geometry.size.height) / 2 - 17
            ZStack {
                Circle().fill(.black.opacity(0.38))
                Circle().stroke(.white.opacity(0.28), lineWidth: 1)
                Circle().fill(.white.opacity(0.68))
                    .frame(width: 30, height: 30)
                    .offset(offset)
                Text(title)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.65))
                    .offset(y: 26)
            }
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let dx = value.location.x - geometry.size.width / 2
                        let dy = value.location.y - geometry.size.height / 2
                        let distance = max(sqrt(dx * dx + dy * dy), 1)
                        let factor = min(1, radius / distance)
                        let x = dx * factor
                        let y = dy * factor
                        offset = CGSize(width: x, height: y)
                        onMove(
                            Int16(max(-1, min(1, x / radius)) * 32767),
                            Int16(max(-1, min(1, -y / radius)) * 32767)
                        )
                    }
                    .onEnded { _ in
                        offset = .zero
                        onMove(0, 0)
                    }
            )
        }
        .frame(width: 70, height: 70)
    }
}
