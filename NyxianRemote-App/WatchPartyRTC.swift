import Foundation
import SwiftUI
import WebRTC
import SocketIO
import ReplayKit
import AVFoundation
import CoreVideo
import CoreGraphics
import QuartzCore

@MainActor
final class WatchPartyRTC: NSObject, ObservableObject {
    static let shared = WatchPartyRTC()

    @Published private(set) var remoteVideoTrack: RTCVideoTrack?
    @Published private(set) var connectionState = "Connecting…"
    @Published private(set) var isConnected = false

    private let apiURL = URL(string: "https://watchusparty-api.onrender.com")!
    private var manager: SocketManager?
    private var socket: SocketIOClient?
    private var factory: RTCPeerConnectionFactory?
    private var peer: RTCPeerConnection?
    private var videoSource: RTCVideoSource?
    private var videoCapturer: RTCVideoCapturer?
    private var localVideoTrack: RTCVideoTrack?
    private var localAudioTrack: RTCAudioTrack?
    private var roomID: String?
    private var host = false
    private var pendingICE: [RTCIceCandidate] = []
    private var lastVideoFrame = Date.distantPast
    private let targetFramesPerSecond: TimeInterval = 30
    private var isMakingOffer = false

    private override init() { super.init() }

    func connect(roomID: String, token: String, isHost: Bool) {
        guard self.roomID != roomID || socket == nil else { return }
        disconnect()
        self.roomID = roomID
        self.host = isHost
        connectionState = "Connecting to Watch Party…"

        RTCInitializeSSL()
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
            self?.remoteVideoTrack = nil
            self?.isConnected = false
            self?.connectionState = "Viewer disconnected"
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
            self?.isConnected = false
            self?.connectionState = "Signaling disconnected — reconnecting…"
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

        let source = factory.videoSource()
        videoSource = source
        videoCapturer = RTCVideoCapturer(delegate: source)
        let video = factory.videoTrack(with: source, trackId: "nyxian-screen")
        localVideoTrack = video
        _ = connection.add(video, streamIds: ["nyxian-watch-party"])

        let audioSource = factory.audioSource(with: constraints)
        let audio = factory.audioTrack(with: audioSource, trackId: "nyxian-voice")
        localAudioTrack = audio
        _ = connection.add(audio, streamIds: ["nyxian-watch-party"])

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
        } catch {
            connectionState = "Video ready; microphone audio unavailable"
        }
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

    func publishFrame(_ image: UIImage) {
        guard host, let source = videoSource, let capturer = videoCapturer,
              Date().timeIntervalSince(lastVideoFrame) >= (1.0 / targetFramesPerSecond),
              let cgImage = image.cgImage else { return }
        lastVideoFrame = Date()
        let width = cgImage.width
        let height = cgImage.height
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
        localAudioTrack = nil
        remoteVideoTrack = nil
        pendingICE.removeAll()
        roomID = nil
        isConnected = false
        connectionState = "Disconnected"
        RTCCleanupSSL()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

extension WatchPartyRTC: RTCPeerConnectionDelegate {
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
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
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
