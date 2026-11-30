import SwiftUI
import Combine
import UIKit
import GameController

struct RemotePlayView: View {
    let consoleName: String
    let consoleIP: String
    let accountID: String
    let hardwareID: String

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

    @State private var status = "Starting local Remote Play…"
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

    private let frameTimer = Timer.publish(every: 1.0 / 60.0, on: .main, in: .common).autoconnect()

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.ignoresSafeArea()
                if let frame {
                    renderedFrame(frame, size: proxy.size)
                        .scaleEffect(zoomScale)
                        .offset(zoomOffset)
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

                VStack {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(consoleName).font(.headline)
                            Text(status).font(.caption).foregroundStyle(.white.opacity(0.75))
                            if !controllerName.isEmpty {
                                Text(controllerName).font(.caption2).foregroundStyle(.green.opacity(0.9))
                            }
                        }
                        Spacer()
                        Button {
                            dismiss()
                        } label: {
                            Label("Disconnect", systemImage: "xmark.circle.fill")
                                .font(.caption.bold())
                                .padding(10)
                                .background(.black.opacity(0.6))
                                .clipShape(Capsule())
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    Spacer()
                    if showControls {
                        controllerOverlay
                            .padding(.horizontal, 14)
                            .padding(.bottom, 24)
                            .opacity(controlsOpacity)
                    }
                }
            }
            .ignoresSafeArea()
        }
        .onAppear { startStream() }
        .onReceive(frameTimer) { _ in
            if let latest = nyxian_copy_latest_frame_image() { frame = latest }
            let latestStatus = String(cString: nyxian_stream_status())
            if !latestStatus.isEmpty { status = latestStatus }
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
            if didStart {
                didStart = false
                DispatchQueue.global(qos: .userInitiated).async {
                    nyxian_stop_stream()
                }
            }
        }
        .preferredColorScheme(.dark)
    }


    @ViewBuilder
    private func renderedFrame(_ frame: UIImage, size: CGSize) -> some View {
        let image = Image(uiImage: frame).resizable().interpolation(.high)
        switch visualFilter {
        case "Vivid":
            image.saturation(1.55).contrast(1.12).brightness(0.02)
                .aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                .frame(width: size.width, height: size.height).clipped()
        case "Monochrome", "Noir":
            image.saturation(0).contrast(visualFilter == "Noir" ? 1.55 : 1.05)
                .aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                .frame(width: size.width, height: size.height).clipped()
        case "Sepia", "Vintage":
            image.saturation(0.55).colorMultiply(Color(red: 1, green: 0.83, blue: 0.62))
                .contrast(visualFilter == "Vintage" ? 0.9 : 1.08)
                .aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                .frame(width: size.width, height: size.height).clipped()
        case "Warm":
            image.colorMultiply(Color(red: 1, green: 0.94, blue: 0.82)).saturation(1.12)
                .aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                .frame(width: size.width, height: size.height).clipped()
        case "Cool":
            image.colorMultiply(Color(red: 0.84, green: 0.92, blue: 1)).saturation(1.08)
                .aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                .frame(width: size.width, height: size.height).clipped()
        case "Cinema":
            image.contrast(1.2).saturation(0.82).brightness(-0.025)
                .aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                .frame(width: size.width, height: size.height).clipped()
        case "Arcade":
            image.saturation(1.8).contrast(1.3).brightness(0.015)
                .aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                .frame(width: size.width, height: size.height).clipped()
        case "Night":
            image.brightness(-0.08).contrast(1.12).colorMultiply(Color(red: 0.82, green: 0.9, blue: 1))
                .aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                .frame(width: size.width, height: size.height).clipped()
        case "Bright":
            image.brightness(0.08).contrast(1.04).saturation(1.08)
                .aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                .frame(width: size.width, height: size.height).clipped()
        case "Soft":
            image.saturation(0.85).contrast(0.88).brightness(0.025)
                .aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                .frame(width: size.width, height: size.height).clipped()
        case "High Contrast":
            image.contrast(1.45).saturation(1.12)
                .aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                .frame(width: size.width, height: size.height).clipped()
        case "Emerald":
            image.colorMultiply(Color(red: 0.82, green: 1, blue: 0.88)).saturation(1.15)
                .aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                .frame(width: size.width, height: size.height).clipped()
        case "Crimson":
            image.colorMultiply(Color(red: 1, green: 0.82, blue: 0.84)).saturation(1.18)
                .aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                .frame(width: size.width, height: size.height).clipped()
        default:
            if screenMode == "Stretch" {
                image.frame(width: size.width, height: size.height).clipped()
            } else {
                image.aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                    .frame(width: size.width, height: size.height).clipped()
            }
        }
    }

    private var controllerOverlay: some View {
        HStack(alignment: .bottom) {
            VStack(spacing: 7) {
                AnalogStickPad(title: "L") { x, y in leftX = x; leftY = y; sendInput() }
                controlButton("▲", bit: 1 << 6)
                HStack(spacing: 7) {
                    controlButton("◀", bit: 1 << 4)
                    controlButton("▼", bit: 1 << 7)
                    controlButton("▶", bit: 1 << 5)
                }
                HStack(spacing: 8) {
                    controlButton("L1", bit: 1 << 8)
                    triggerButton("L2", left: true)
                }
            }
            Spacer(minLength: 8)
            VStack(spacing: 8) {
                AnalogStickPad(title: "R") { x, y in rightX = x; rightY = y; sendInput() }
                HStack(spacing: 8) {
                    controlButton("△", bit: 1 << 3)
                    controlButton("□", bit: 1 << 2)
                }
                HStack(spacing: 8) {
                    controlButton("×", bit: 1 << 0)
                    controlButton("○", bit: 1 << 1)
                }
                HStack(spacing: 8) {
                    triggerButton("R2", left: false)
                    controlButton("R1", bit: 1 << 9)
                }
                HStack(spacing: 6) {
                    controlButton("OPT", bit: 1 << 12)
                    controlButton("PAD", bit: 1 << 14)
                    controlButton("PS", bit: 1 << 15)
                }
            }
        }
        .padding(12)
        .background(.black.opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private func controlButton(_ title: String, bit: UInt32) -> some View {
        Text(title)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 43, height: 43)
            .background(.white.opacity(0.17))
            .clipShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in setButton(bit, pressed: true) }
                    .onEnded { _ in setButton(bit, pressed: false) }
            )
    }

    private func triggerButton(_ title: String, left: Bool) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 43, height: 34)
            .background(.white.opacity(0.17))
            .clipShape(RoundedRectangle(cornerRadius: 9))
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

    private func sendInput() {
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
                    nyxian_start_local_stream(account, hardware, UInt32(resolution), UInt32(fps), UInt32(bitrate), buffer, audioEnabled ? 1 : 0, reconnect ? 1 : 0)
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
                Circle().fill(.white.opacity(0.10))
                Circle().stroke(.white.opacity(0.28), lineWidth: 1)
                Circle().fill(.white.opacity(0.55))
                    .frame(width: 32, height: 32)
                    .offset(offset)
                Text(title)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.65))
                    .offset(y: 27)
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
        .frame(width: 76, height: 76)
    }
}
