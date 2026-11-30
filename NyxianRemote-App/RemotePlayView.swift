import SwiftUI
import Combine
import UIKit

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

    private let frameTimer = Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.ignoresSafeArea()
                if let frame {
                    if screenMode == "Stretch" {
                        Image(uiImage: frame)
                            .resizable()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                    } else {
                        Image(uiImage: frame)
                            .resizable()
                            .aspectRatio(contentMode: screenMode == "Fill" ? .fill : .fit)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                    }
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
                        }
                        Spacer()
                        Button {
                            nyxian_stop_stream()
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
        }
        .onDisappear {
            if didStart { nyxian_stop_stream() }
        }
        .preferredColorScheme(.dark)
    }

    private var controllerOverlay: some View {
        HStack(alignment: .bottom) {
            VStack(spacing: 7) {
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

    private func startStream() {
        guard !didStart else { return }
        guard !accountID.isEmpty, !hardwareID.isEmpty else {
            status = "Pair this PS5 again to save its account and hardware IDs."
            return
        }
        didStart = true
        let buffer: UInt32 = performance == "Low Latency" ? 5 : (performance == "Smooth" ? 40 : 20)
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
