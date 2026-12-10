import Foundation
import SwiftUI
import WebRTC
import SocketIO
import ReplayKit
import CoreVideo
import CoreGraphics
import QuartzCore

@MainActor
final class WatchPartyRTC: NSObject, ObservableObject {
    static let shared = WatchPartyRTC()

    @Published private(set) var remoteVideoTrack: RTCVideoTrack?
    @Published private(set) var connectionState = "Connecting…"
    @Published private(set) var isConnected = false
    @Published private(set) var guestControlRequested = false
    @Published private(set) var guestHasControl = false
    @Published private(set) var controlChannelReady = false
    @Published private(set) var activeControlMode = "handoff"
    var onRemoteControllerState: ((UInt32, UInt8, UInt8, Int16, Int16, Int16, Int16) -> Void)?

    private let apiURL = URL(string: "https://watchusparty-api.onrender.com")!
    private var manager: SocketManager?
    private var socket: SocketIOClient?
    private var factory: RTCPeerConnectionFactory?
    private var peer: RTCPeerConnection?
    private var controlChannel: RTCDataChannel?
    private var videoSource: RTCVideoSource?
    private var videoCapturer: RTCVideoCapturer?
    private var localVideoTrack: RTCVideoTrack?
    private var roomID: String?
    private var host = false
    private var pendingICE: [RTCIceCandidate] = []
    private var lastVideoFrame = Date.distantPast
    // Keep Watch Party capture lighter than Remote Play while preserving readable 720p detail on supported devices.
    private let targetFramesPerSecond: TimeInterval = 24
    private var isMakingOffer = false

    private override init() {
        super.init()
        // WebRTC's SSL runtime is process-wide: initialize once, not on every room join.
        RTCInitializeSSL()
    }

    func connect(roomID: String, token: String, isHost: Bool) {
        guard self.roomID != roomID || socket == nil else { return }
        disconnect()
        self.roomID = roomID
        self.host = isHost
        connectionState = "Connecting to Watch Party…"

        factory = RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(),
            decoderFactory: RTCDefaultVideoDecoderFactory()
        )

        let manager = SocketManager(socketURL: apiURL, config: [
            .compress,
            .forceWebsockets(true),
            .extraHeaders(["Authorization": "Bearer \(token)"]),
            .reconnects(true),
            .reconnectAttempts(-1)
        ])
        self.manager = manager
        let socket = manager.defaultSocket
        self.socket = socket

        socket.on(clientEvent: .connect) { [weak self] _, _ in
            guard let self, let roomID = self.roomID else { return }
            self.connectionState = "Connected to signaling"
            socket.emitWithAck("party:join", ["partyId": roomID]).timingOut(after: 8) { [weak self] data in
                guard let self else { return }
                let result = data.first as? [String: Any]
                guard (result?["ok"] as? Bool) == true else {
                    self.connectionState = "Could not join the live signal room"
                    return
                }
                if self.host {
                    self.preparePeer()
                    self.connectionState = "Signaling ready — waiting for viewer…"
                }
            }
        }

        socket.on("party:state") { [weak self] data, _ in
            guard let self, self.host, let state = data.first as? [String: Any],
                  let count = state["activeCount"] as? Int else { return }
            if count >= 2 {
                // Presence can arrive before the party:join acknowledgement.
                // Ensure the host peer exists before attempting negotiation.
                self.preparePeer()
                self.connectionState = "Viewer joined — starting video negotiation…"
                self.makeOfferIfReady()
            } else {
                self.connectionState = "Signaling ready — waiting for viewer…"
            }
        }

        socket.on("rtc:offer") { [weak self] data, _ in
            guard let self, !self.host, let payload = data.first as? [String: Any],
                  let sdp = payload["sdp"] as? String else { return }
            self.receiveOffer(sdp)
        }
        socket.on("rtc:answer") { [weak self] data, _ in
            guard let self, self.host, let payload = data.first as? [String: Any],
                  let sdp = payload["sdp"] as? String, let peer = self.peer else { return }
            peer.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp)) { [weak self] error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if error == nil {
                        self.flushICE()
                        self.connectionState = "Negotiating secure video…"
                    } else { self.connectionState = "Could not apply viewer answer" }
                }
            }
        }
        socket.on("rtc:ice") { [weak self] data, _ in
            guard let self, let payload = data.first as? [String: Any],
                  let value = payload["candidate"] as? [String: Any],
                  let candidate = value["candidate"] as? String else { return }
            let mid = value["sdpMid"] as? String
            let line = (value["sdpMLineIndex"] as? Int) ?? 0
            self.addICE(RTCIceCandidate(sdp: candidate, sdpMLineIndex: Int32(line), sdpMid: mid))
        }
        socket.on("rtc:hangup") { [weak self] _, _ in
            guard let self else { return }
            self.remoteVideoTrack = nil
            self.isConnected = false
            self.connectionState = "Viewer disconnected"
            if self.host { self.revokeController() }
        }
        socket.on(clientEvent: .error) { [weak self] data, _ in
            let detail = data.first.map { String(describing: $0) } ?? "Unknown signaling error"
            self?.isConnected = false
            self?.connectionState = "Signaling error: " + String(detail.prefix(100))
        }
        socket.on("server:error") { [weak self] data, _ in
            let payload = data.first as? [String: Any]
            let message = payload?["message"] as? String ?? "The server rejected signaling."
            self?.connectionState = message
        }
        socket.on(clientEvent: .disconnect) { [weak self] _, _ in
            guard let self else { return }
            self.isConnected = false
            self.connectionState = "Signaling disconnected — reconnecting…"
            if self.host { self.revokeController() }
        }
        socket.connect()
        connectionState = "Connecting to WatchUsParty signaling…"
    }

    private func preparePeer() {
        guard peer == nil, let factory else { return }
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceServers = [
            RTCIceServer(urlStrings: ["stun:stun.l.google.com:19302"]),
            RTCIceServer(urlStrings: ["stun:stun1.l.google.com:19302"])
        ]
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let connection = factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            connectionState = "Could not create WebRTC connection"
            return
        }
        peer = connection
        if host {
            let channelConfig = RTCDataChannelConfiguration()
            channelConfig.isOrdered = true
            controlChannel = connection.dataChannel(forLabel: "nyxian-controller", configuration: channelConfig)
            controlChannel?.delegate = self
        }

        let source = factory.videoSource()
        videoSource = source
        videoCapturer = RTCVideoCapturer(delegate: source)
        let video = factory.videoTrack(with: source, trackId: "nyxian-screen")
        localVideoTrack = video
        _ = connection.add(video, streamIds: ["nyxian-watch-party"])

        // This feature shares gameplay video and text chat only. Do not start
        // microphone capture: it is unnecessary and can terminate older iOS
        // installs when microphone privacy usage text is absent.
    }

    private func makeOfferIfReady() {
        guard host, !isMakingOffer, let peer, socket?.status == .connected else { return }
        isMakingOffer = true
        if peer.signalingState != .stable {
            isMakingOffer = false
            return
        }
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        peer.offer(for: constraints) { [weak self] offer, error in
            guard let self, let offer, error == nil else {
                DispatchQueue.main.async { self?.isMakingOffer = false }
                return
            }
            peer.setLocalDescription(offer) { [weak self] error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isMakingOffer = false
                    guard error == nil, let roomID = self.roomID else {
                        self.connectionState = "Could not create the video offer"
                        return
                    }
                    self.socket?.emit("rtc:offer", ["partyId": roomID, "sdp": offer.sdp])
                    self.connectionState = "Waiting for viewer…"
                }
            }
        }
    }

    private func receiveOffer(_ sdp: String) {
        preparePeer()
        guard let peer else { return }
        peer.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: sdp)) { [weak self] error in
            guard let self, error == nil else { return }
            self.flushICE()
            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            peer.answer(for: constraints) { answer, answerError in
                guard let answer, answerError == nil else { return }
                peer.setLocalDescription(answer) { [weak self] localError in
                    guard let self, localError == nil, let roomID = self.roomID else { return }
                    self.socket?.emit("rtc:answer", ["partyId": roomID, "sdp": answer.sdp])
                    self.connectionState = "Connecting to host video…"
                }
            }
        }
    }

    func requestController() {
        sendControlMessage(["type": "control_request"])
    }

    func approveController(mode: String = "handoff") {
        guard host else { return }
        activeControlMode = mode == "coop" ? "coop" : "handoff"
        guestControlRequested = false
        guestHasControl = true
        if activeControlMode == "handoff" {
            onRemoteControllerState?(0, 0, 0, 0, 0, 0, 0)
        }
        sendControlMessage(["type": "control_granted", "mode": activeControlMode])
    }

    func revokeController() {
        guard host else { return }
        guestHasControl = false
        guestControlRequested = false
        activeControlMode = "handoff"
        sendControlMessage(["type": "control_revoked"])
        onRemoteControllerState?(0, 0, 0, 0, 0, 0, 0)
    }

    func sendGuestController(buttons: UInt32, l2: UInt8 = 0, r2: UInt8 = 0,
                             leftX: Int16 = 0, leftY: Int16 = 0,
                             rightX: Int16 = 0, rightY: Int16 = 0) {
        guard !host, guestHasControl else { return }
        sendControlMessage([
            "type": "controller", "buttons": Int(buttons), "l2": Int(l2), "r2": Int(r2),
            "leftX": Int(leftX), "leftY": Int(leftY), "rightX": Int(rightX), "rightY": Int(rightY)
        ])
    }

    private func sendControlMessage(_ payload: [String: Any]) {
        guard let channel = controlChannel, channel.readyState == .open,
              let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        channel.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    private func receiveControlMessage(_ data: Data) {
        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = payload["type"] as? String else { return }
        switch type {
        case "control_request":
            if host { guestControlRequested = true }
        case "control_granted":
            if !host {
                guestHasControl = true
                activeControlMode = (payload["mode"] as? String) == "coop" ? "coop" : "handoff"
            }
        case "control_revoked":
            if !host {
                guestHasControl = false
                activeControlMode = "handoff"
            }
        case "control_denied":
            if !host {
                connectionState = "The host declined controller access."
            }
        case "controller":
            guard host, guestHasControl else { return }
            let buttons = UInt32(clamping: payload["buttons"] as? Int ?? 0)
            let l2 = UInt8(clamping: payload["l2"] as? Int ?? 0)
            let r2 = UInt8(clamping: payload["r2"] as? Int ?? 0)
            let lx = Int16(clamping: payload["leftX"] as? Int ?? 0)
            let ly = Int16(clamping: payload["leftY"] as? Int ?? 0)
            let rx = Int16(clamping: payload["rightX"] as? Int ?? 0)
            let ry = Int16(clamping: payload["rightY"] as? Int ?? 0)
            onRemoteControllerState?(buttons, l2, r2, lx, ly, rx, ry)
        default: break
        }
    }

    func publishFrame(_ image: UIImage) {
        guard host, let source = videoSource, let capturer = videoCapturer,
              Date().timeIntervalSince(lastVideoFrame) >= (1.0 / targetFramesPerSecond),
              let cgImage = image.cgImage else { return }
        lastVideoFrame = Date()
        // Downscale before allocating the pixel buffer to keep older iPads stable.
        let scale = min(1.0, min(1280.0 / CGFloat(cgImage.width), 720.0 / CGFloat(cgImage.height)))
        let width = max(2, Int((CGFloat(cgImage.width) * scale).rounded()))
        let height = max(2, Int((CGFloat(cgImage.height) * scale).rounded()))
        var pixelBuffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &pixelBuffer) == kCVReturnSuccess,
              let buffer = pixelBuffer else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let context = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let rtcBuffer = RTCCVPixelBuffer(pixelBuffer: buffer)
        let timestamp = Int64(CACurrentMediaTime() * 1_000_000_000)
        source.capturer(capturer, didCapture: RTCVideoFrame(buffer: rtcBuffer, rotation: ._0, timeStampNs: timestamp))
    }

    private func addICE(_ candidate: RTCIceCandidate) {
        guard let peer else { pendingICE.append(candidate); return }
        if peer.remoteDescription == nil { pendingICE.append(candidate) }
        else { peer.add(candidate) }
    }

    private func flushICE() {
        guard let peer, peer.remoteDescription != nil else { return }
        let candidates = pendingICE
        pendingICE.removeAll()
        candidates.forEach { peer.add($0) }
    }

    func disconnect() {
        if let roomID { socket?.emit("rtc:hangup", ["partyId": roomID]) }
        peer?.close()
        peer = nil
        socket?.disconnect()
        manager?.disconnect()
        socket = nil
        manager = nil
        videoSource = nil
        videoCapturer = nil
        localVideoTrack = nil
        remoteVideoTrack = nil
        pendingICE.removeAll()
        controlChannel = nil
        controlChannelReady = false
        guestControlRequested = false
        guestHasControl = false
        activeControlMode = "handoff"
        onRemoteControllerState?(0, 0, 0, 0, 0, 0, 0)
        onRemoteControllerState = nil
        roomID = nil
        isConnected = false
        connectionState = "Disconnected"
        factory = nil
    }
}

extension WatchPartyRTC: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        Task { @MainActor in
            self.controlChannel = dataChannel
            dataChannel.delegate = self
            self.controlChannelReady = dataChannel.readyState == .open
        }
    }
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {
        if let track = stream.videoTracks.first { Task { @MainActor in self.remoteVideoTrack = track } }
    }
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {
        Task { @MainActor in self.remoteVideoTrack = nil }
    }
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        Task { @MainActor in
            self.isConnected = newState == .connected || newState == .completed
            self.connectionState = self.isConnected ? "Live • WebRTC connected" : "WebRTC: \(newState.rawValue)"
            if self.host && !self.isConnected { self.revokeController() }
        }
    }
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        Task { @MainActor in
            guard let roomID = self.roomID else { return }
            self.socket?.emit("rtc:ice", ["partyId": roomID, "candidate": [
                "candidate": candidate.sdp,
                "sdpMid": candidate.sdpMid as Any,
                "sdpMLineIndex": Int(candidate.sdpMLineIndex)
            ]])
        }
    }
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didStartReceivingOn transceiver: RTCRtpTransceiver) {
        if let track = transceiver.receiver.track as? RTCVideoTrack {
            Task { @MainActor in self.remoteVideoTrack = track }
        }
    }
}

struct WatchPartyRTCVideoView: UIViewRepresentable {
    let track: RTCVideoTrack

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView(frame: .zero)
        view.videoContentMode = .scaleAspectFit
        track.add(view)
        return view
    }

    func updateUIView(_ view: RTCMTLVideoView, context: Context) {
        // The track is attached when the view is created; remote track replacement
        // is handled by SwiftUI rebuilding this representable.
    }

    static func dismantleUIView(_ view: RTCMTLVideoView, coordinator: ()) {
        // Renderer removal is performed by RTCVideoTrack when the track is released.
    }
}


extension WatchPartyRTC: RTCDataChannelDelegate {
    nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        Task { @MainActor in
            self.controlChannelReady = dataChannel.readyState == .open
        }
    }

    nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary else { return }
        let data = buffer.data
        Task { @MainActor in self.receiveControlMessage(data) }
    }
}
