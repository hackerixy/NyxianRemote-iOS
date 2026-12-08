import SwiftUI
import Combine
import UIKit
import Foundation

private let watchPartyAPI = URL(string: "https://watchusparty-api.onrender.com")!

struct WatchPartyMessage: Decodable, Identifiable {
    let id: String
    let username: String
    let message: String
    let createdAt: String
}

@MainActor
final class WatchPartyService: ObservableObject {
    static let shared = WatchPartyService()

    @Published private(set) var activeRoomID: String?
    @Published private(set) var inviteCode: String?
    @Published private(set) var isHost = false
    @Published private(set) var isBroadcasting = false

    private let defaults = UserDefaults.standard
    private var token = ""
    private var lastFrameAt = Date.distantPast
    private var frameSequence = 0

    private init() {
        activeRoomID = defaults.string(forKey: "nyxian.watchParty.roomID")
        inviteCode = defaults.string(forKey: "nyxian.watchParty.inviteCode")
        isHost = defaults.bool(forKey: "nyxian.watchParty.isHost")
        isBroadcasting = defaults.bool(forKey: "nyxian.watchParty.isBroadcasting") && isHost && activeRoomID != nil
    }

    private func guestIdentity() -> (String, String) {
        let keyName = "nyxian.watchParty.guestKey"
        let userNameKey = "nyxian.watchParty.guestUsername"
        let key = defaults.string(forKey: keyName) ?? UUID().uuidString + UUID().uuidString
        let username = defaults.string(forKey: userNameKey) ?? "nyx" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
        defaults.set(key, forKey: keyName)
        defaults.set(username, forKey: userNameKey)
        return (key, username)
    }

    private func ensureAuth() async throws {
        if !token.isEmpty {
            var check = URLRequest(url: watchPartyAPI.appendingPathComponent("auth/me"))
            check.httpMethod = "GET"
            check.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let (_, response) = try? await URLSession.shared.data(for: check),
               (response as? HTTPURLResponse)?.statusCode == 200 { return }
        }
        if let saved = defaults.string(forKey: "nyxian.watchParty.accessToken"), !saved.isEmpty {
            token = saved
            var check = URLRequest(url: watchPartyAPI.appendingPathComponent("auth/me"))
            check.httpMethod = "GET"
            check.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let (_, response) = try? await URLSession.shared.data(for: check),
               (response as? HTTPURLResponse)?.statusCode == 200 { return }
        }

        let (key, username) = guestIdentity()
        var request = URLRequest(url: watchPartyAPI.appendingPathComponent("auth/guest"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["username": username, "guestKey": key])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["accessToken"] as? String else {
            throw NSError(domain: "NyxianWatchParty", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not start a Watch Party guest session."])
        }
        token = accessToken
        defaults.set(accessToken, forKey: "nyxian.watchParty.accessToken")
    }

    private func perform(_ path: String, method: String = "GET", body: [String: Any]? = nil, query: [URLQueryItem] = []) async throws -> Data {
        try await ensureAuth()
        var components = URLComponents(url: watchPartyAPI.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.timeoutInterval = 12
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let detail = String(data: data, encoding: .utf8) ?? "Request failed."
            throw NSError(domain: "NyxianWatchParty", code: (response as? HTTPURLResponse)?.statusCode ?? -1, userInfo: [NSLocalizedDescriptionKey: detail])
        }
        return data
    }

    func createFreshRoom() async throws {
        // Leave the saved room first so an expired invite code is never reused.
        if activeRoomID != nil {
            await endRoom()
        }
        try await createRoom()
    }

    func createRoom() async throws {
        let data = try await perform("parties", method: "POST", body: ["name": "Nyxian Remote Play", "visibility": "PRIVATE"])
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String, let code = json["inviteCode"] as? String else {
            throw NSError(domain: "NyxianWatchParty", code: 2, userInfo: [NSLocalizedDescriptionKey: "The server did not return a room code."])
        }
        activeRoomID = id
        inviteCode = code
        isHost = true
        isBroadcasting = true
        frameSequence = 0
        persistRoom()
    }

    func joinRoom(code rawCode: String) async throws {
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !code.isEmpty else { throw NSError(domain: "NyxianWatchParty", code: 3, userInfo: [NSLocalizedDescriptionKey: "Enter a room code."]) }
        let escaped = code.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? code
        let data = try await perform("parties/\(escaped)/join", method: "POST", body: ["inviteCode": code])
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String else {
            throw NSError(domain: "NyxianWatchParty", code: 4, userInfo: [NSLocalizedDescriptionKey: "Could not join that room."])
        }
        activeRoomID = id
        inviteCode = code
        isHost = false
        isBroadcasting = false
        frameSequence = 0
        persistRoom()
    }

    private func persistRoom() {
        defaults.set(activeRoomID, forKey: "nyxian.watchParty.roomID")
        defaults.set(inviteCode, forKey: "nyxian.watchParty.inviteCode")
        defaults.set(isHost, forKey: "nyxian.watchParty.isHost")
        defaults.set(isBroadcasting, forKey: "nyxian.watchParty.isBroadcasting")
    }

    func publishFrame(_ image: UIImage) async {
        guard isBroadcasting, let roomID = activeRoomID, Date().timeIntervalSince(lastFrameAt) >= 0.20 else { return }
        lastFrameAt = Date()
        frameSequence += 1
        let target = CGSize(width: 480, height: 270)
        let sourceSize = image.size
        guard sourceSize.width > 0, sourceSize.height > 0 else { return }
        let scale = min(target.width / sourceSize.width, target.height / sourceSize.height)
        let drawSize = CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        let origin = CGPoint(x: (target.width - drawSize.width) / 2, y: (target.height - drawSize.height) / 2)
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { context in
            UIColor.black.setFill()
            context.cgContext.fill(CGRect(origin: .zero, size: target))
            image.draw(in: CGRect(origin: origin, size: drawSize))
        }
        guard var jpeg = resized.jpegData(compressionQuality: 0.34) else { return }
        if jpeg.count > 70_000, let smaller = resized.jpegData(compressionQuality: 0.16) { jpeg = smaller }
        guard jpeg.count <= 70_000 else { return }
        let base64 = jpeg.base64EncodedString()
        _ = try? await perform("parties/\(roomID)/frame", method: "POST", body: ["jpegBase64": base64, "sequence": frameSequence])
    }

    func fetchFrame(after sequence: Int) async -> (UIImage, Int)? {
        guard let roomID = activeRoomID else { return nil }
        guard let data = try? await perform("parties/\(roomID)/frame?after=\(sequence)") else { return nil }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let base64 = json["jpegBase64"] as? String,
              let bytes = Data(base64Encoded: base64),
              let image = UIImage(data: bytes),
              let next = json["sequence"] as? Int else { return nil }
        return (image, next)
    }

    func fetchChat() async -> [WatchPartyMessage] {
        guard let roomID = activeRoomID,
              let data = try? await perform("parties/\(roomID)/chat"),
              let messages = try? JSONDecoder().decode([WatchPartyMessage].self, from: data) else { return [] }
        return messages
    }

    func sendChat(_ message: String) async throws {
        guard let roomID = activeRoomID else { return }
        _ = try await perform("parties/\(roomID)/chat", method: "POST", body: ["message": message])
    }

    func accessToken() async throws -> String {
        try await ensureAuth()
        return token
    }

    func startBroadcast() {
        guard isHost, activeRoomID != nil else { return }
        isBroadcasting = true
        persistRoom()
    }

    func stopBroadcast() async {
        guard isHost, let roomID = activeRoomID, isBroadcasting else { return }
        isBroadcasting = false
        persistRoom()
        _ = try? await perform("parties/\(roomID)/frame", method: "DELETE")
    }

    func endRoom() async {
        guard let roomID = activeRoomID else { return }
        await stopBroadcast()
        WatchPartyRTC.shared.disconnect()
        _ = try? await perform("parties/\(roomID)/leave", method: "DELETE")
        activeRoomID = nil
        inviteCode = nil
        isHost = false
        isBroadcasting = false
        frameSequence = 0
        defaults.removeObject(forKey: "nyxian.watchParty.roomID")
        defaults.removeObject(forKey: "nyxian.watchParty.inviteCode")
        defaults.removeObject(forKey: "nyxian.watchParty.isHost")
        defaults.removeObject(forKey: "nyxian.watchParty.isBroadcasting")
    }
}

enum WatchPartyLobbyMode {
    case host
    case join
}

struct WatchPartyLobbyView: View {
    let mode: WatchPartyLobbyMode
    @Environment(\.dismiss) private var dismiss
    @StateObject private var service = WatchPartyService.shared
    @State private var roomActive = false
    @State private var roomCode = ""
    @State private var busy = false
    @State private var error = ""

    var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.035, green: 0.045, blue: 0.085).ignoresSafeArea()
                if roomActive {
                    WatchPartyRoomView(onClose: { if !service.isHost { Task { await service.endRoom() } }; roomActive = false; dismiss() })
                } else {
                    VStack(alignment: .leading, spacing: 20) {
                        Label("NYXIAN WATCH PARTY", systemImage: "dot.radiowaves.left.and.right")
                            .font(.system(size: 12, weight: .black)).tracking(2).foregroundStyle(.blue)
                        Text(mode == .host ? "Share your gameplay." : "Watch together.")
                            .font(.system(size: 30, weight: .bold)).foregroundStyle(.white)
                        Text(mode == .host
                             ? "Create a private room, then keep playing. Your iPad guest can join with the invite code."
                             : "Enter the private room code shared by the player on their iPhone.")
                            .font(.system(size: 14)).foregroundStyle(.white.opacity(0.65))
                        if mode == .join {
                            TextField("ROOM CODE", text: $roomCode)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .font(.system(size: 20, weight: .bold, design: .monospaced))
                                .padding(16).background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 13))
                                .foregroundStyle(.white)
                        }
                        if !error.isEmpty {
                            Text(error).font(.system(size: 12)).foregroundStyle(.red)
                        }
                        Button {
                            Task {
                                busy = true
                                error = ""
                                do {
                                    if mode == .host { try await service.createRoom() }
                                    else { try await service.joinRoom(code: roomCode) }
                                    roomActive = true
                                } catch { self.error = error.localizedDescription }
                                busy = false
                            }
                        } label: {
                            HStack {
                                if busy { ProgressView().tint(.white) }
                                Text(mode == .host ? "Create Private Room" : "Join Watch Party")
                            }
                            .font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).padding(17)
                            .background(Color.blue, in: RoundedRectangle(cornerRadius: 14))
                        }
                        .disabled(busy || (mode == .join && roomCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                        Spacer()
                        Text("Private rooms • Live gameplay • Chat")
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.4))
                    }
                    .padding(24)
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Close") { dismiss() }.foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if service.activeRoomID != nil { roomActive = true }
        }
    }
}

private struct WatchPartyRoomView: View {
    let onClose: () -> Void
    @StateObject private var service = WatchPartyService.shared
    @StateObject private var rtc = WatchPartyRTC.shared
    @State private var image: UIImage?
    @State private var messages: [WatchPartyMessage] = []
    @State private var draft = ""
    @State private var sequence = -1
    @State private var refreshingCode = false
    @State private var roomError = ""
    @State private var frameTask: Task<Void, Never>?
    @State private var chatTask: Task<Void, Never>?
    @State private var controlMode = "handoff"
    @State private var secondPSNAccountID = ""
    @State private var player2PIN = ""
    @State private var seatSetupMessage = ""

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(service.isHost ? "YOUR WATCH PARTY" : "LIVE GAMEPLAY")
                        .font(.system(size: 12, weight: .black)).tracking(1.5).foregroundStyle(.blue)
                    Text(service.isHost ? "Share this code with your viewer" : "Connected to the host")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                }
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white).frame(width: 34, height: 34)
                        .background(.white.opacity(0.1), in: Circle())
                }
            }
            if service.isHost, let code = service.inviteCode {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("INVITE CODE").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.55))
                        Text(code).font(.system(size: 24, weight: .black, design: .monospaced)).tracking(3).foregroundStyle(.white)
                    }
                    Spacer()
                    Button {
                        UIPasteboard.general.string = code
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc").font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white).padding(10).background(Color.blue, in: Capsule())
                    }
                    Button {
                        Task {
                            refreshingCode = true
                            roomError = ""
                            do {
                                await service.stopBroadcast()
                                rtc.disconnect()
                                try await service.createFreshRoom()
                                if let id = service.activeRoomID, let token = try? await service.accessToken() {
                                    rtc.connect(roomID: id, token: token, isHost: true)
                                }
                            } catch {
                                roomError = "Could not create a fresh code: \(error.localizedDescription)"
                            }
                            refreshingCode = false
                        }
                    } label: {
                        if refreshingCode {
                            ProgressView().tint(.white).padding(10)
                        } else {
                            Label("New Code", systemImage: "arrow.clockwise")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.white).padding(10).background(Color.orange, in: Capsule())
                        }
                    }
                    .disabled(refreshingCode)
                    Button {
                        if service.isBroadcasting {
                            Task { await service.stopBroadcast(); rtc.disconnect() }
                        } else {
                            service.startBroadcast()
                            Task {
                                if let id = service.activeRoomID, let token = try? await service.accessToken() {
                                    rtc.connect(roomID: id, token: token, isHost: true)
                                }
                            }
                        }
                    } label: {
                        Label(service.isBroadcasting ? "Stop" : "Start", systemImage: service.isBroadcasting ? "stop.fill" : "dot.radiowaves.left.and.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white).padding(10)
                            .background(service.isBroadcasting ? Color.red : Color.green, in: Capsule())
                    }
                }
                .padding(14).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
                if !roomError.isEmpty {
                    Text(roomError).font(.system(size: 11)).foregroundStyle(.red)
                }
                Text(rtc.connectionState)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Group {
                    if let track = rtc.remoteVideoTrack {
                        WatchPartyRTCVideoView(track: track)
                    } else if let image {
                        Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        VStack(spacing: 10) {
                            ProgressView().tint(.white)
                            Text(rtc.connectionState).font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
                        }
                        .frame(maxWidth: .infinity).frame(height: 210)
                    }
                }
                .frame(maxWidth: .infinity).frame(height: 230)
                .background(.black, in: RoundedRectangle(cornerRadius: 12))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            if service.isHost {
                VStack(alignment: .leading, spacing: 10) {
                    Text("CONTROLLER MODE")
                        .font(.system(size: 10, weight: .black)).tracking(1).foregroundStyle(.white.opacity(0.7))
                    Picker("Controller mode", selection: $controlMode) {
                        Text("Pass Player 1").tag("handoff")
                        Text("2-Player Co-op").tag("coop")
                    }
                    .pickerStyle(.segmented)
                    if controlMode == "coop" {
                        TextField("Second PSN account ID (digits)", text: $secondPSNAccountID)
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                        Button("Add Player 2 to PS5") {
                            let account = secondPSNAccountID.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !account.isEmpty else { seatSetupMessage = "Enter the second PSN account ID."; return }
                            seatSetupMessage = account.withCString { String(cString: nyxian_add_player_seat($0)) }
                        }
                        .font(.system(size: 12, weight: .bold))
                        .frame(maxWidth: .infinity).padding(9)
                        .background(Color.blue, in: RoundedRectangle(cornerRadius: 9))
                        HStack {
                            TextField("PS5 profile PIN (4 digits)", text: $player2PIN)
                                .keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                            Button("Submit PIN") {
                                let pin = player2PIN
                                seatSetupMessage = pin.withCString { String(cString: nyxian_enter_seat_passcode(1, $0)) }
                                player2PIN = ""
                            }
                            .font(.system(size: 11, weight: .bold))
                        }
                        Text("Add Player 2 first. If the PS5 asks for that profile's 4-digit console PIN, enter it here.")
                            .font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
                        if !seatSetupMessage.isEmpty {
                            Text(seatSetupMessage).font(.system(size: 10)).foregroundStyle(.orange)
                        }
                    }
                    HStack {
                        Label(controlMode == "coop" ? "PLAYER 2 CO-OP" : "PLAYER 1 HANDOFF", systemImage: "gamecontroller.fill")
                            .font(.system(size: 10, weight: .black)).tracking(1)
                        Spacer()
                        Text(rtc.guestHasControl ? (controlMode == "coop" ? "PLAYER 2 GUEST" : "PLAYER 1 GUEST") : "HOST CONTROLS")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(rtc.guestHasControl ? .orange : .green)
                    }
                    if rtc.guestControlRequested {
                        HStack {
                            Text("Guest is requesting controller access.")
                                .font(.system(size: 11)).foregroundStyle(.white)
                            Spacer()
                            Button("Approve") { rtc.approveController(mode: controlMode) }
                                .font(.system(size: 11, weight: .bold))
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(Color.green, in: Capsule())
                        }
                    }
                    if rtc.guestHasControl {
                        Button("Take Back Controller") { rtc.revokeController() }
                            .font(.system(size: 12, weight: .bold))
                            .frame(maxWidth: .infinity).padding(10)
                            .background(Color.orange, in: RoundedRectangle(cornerRadius: 10))
                    }
                    Text(rtc.controlChannelReady ? "Secure controller channel ready" : "Waiting for controller channel…")
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                }
                .padding(12).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            } else {
                VStack(spacing: 10) {
                    HStack {
                        Label(rtc.activeControlMode == "coop" ? "PLAYER 2 CO-OP" : "PLAYER 1 CONTROLLER", systemImage: "gamecontroller.fill")
                            .font(.system(size: 10, weight: .black)).tracking(1)
                        Spacer()
                        Text(rtc.guestHasControl ? "CONTROL GRANTED" : "VIEW ONLY")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(rtc.guestHasControl ? .green : .white.opacity(0.5))
                    }
                    if !rtc.guestHasControl {
                        Button("Request Controller") { rtc.requestController() }
                            .font(.system(size: 12, weight: .bold))
                            .frame(maxWidth: .infinity).padding(11)
                            .background(Color.blue, in: RoundedRectangle(cornerRadius: 10))
                    } else {
                        HStack(spacing: 9) {
                            guestPadButton("↑", mask: 1 << 6)
                            guestPadButton("←", mask: 1 << 4)
                            guestPadButton("↓", mask: 1 << 7)
                            guestPadButton("→", mask: 1 << 5)
                            Spacer(minLength: 4)
                            guestPadButton("□", mask: 1 << 2)
                            guestPadButton("△", mask: 1 << 3)
                            guestPadButton("○", mask: 1 << 1)
                            guestPadButton("×", mask: 1 << 0)
                        }
                    }
                }
                .padding(12).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            }
            HStack {
                Text("LIVE CHAT")
                            .font(.system(size: 10, weight: .black)).tracking(1)
                        Spacer()
                        Text(rtc.guestHasControl ? "GUEST CONTROLS" : "HOST CONTROLS")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(rtc.guestHasControl ? .orange : .green)
                    }
                    if rtc.guestControlRequested {
                        HStack {
                            Text("Guest is requesting Player 1.")
                                .font(.system(size: 11)).foregroundStyle(.white)
                            Spacer()
                            Button("Approve") { rtc.approveController() }
                                .font(.system(size: 11, weight: .bold))
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(Color.green, in: Capsule())
                        }
                    }
                    if rtc.guestHasControl {
                        Button("Take Back Controller") { rtc.revokeController() }
                            .font(.system(size: 12, weight: .bold))
                            .frame(maxWidth: .infinity).padding(10)
                            .background(Color.orange, in: RoundedRectangle(cornerRadius: 10))
                    }
                    Text(rtc.controlChannelReady ? "Secure controller channel ready" : "Waiting for controller channel…")
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                }
                .padding(12).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            } else {
                VStack(spacing: 10) {
                    HStack {
                        Label("PLAYER 1 CONTROLLER", systemImage: "gamecontroller.fill")
                            .font(.system(size: 10, weight: .black)).tracking(1)
                        Spacer()
                        Text(rtc.guestHasControl ? "CONTROL GRANTED" : "VIEW ONLY")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(rtc.guestHasControl ? .green : .white.opacity(0.5))
                    }
                    if !rtc.guestHasControl {
                        Button("Request Controller") { rtc.requestController() }
                            .font(.system(size: 12, weight: .bold))
                            .frame(maxWidth: .infinity).padding(11)
                            .background(Color.blue, in: RoundedRectangle(cornerRadius: 10))
                    } else {
                        HStack(spacing: 9) {
                            guestPadButton("↑", mask: 1 << 6)
                            guestPadButton("←", mask: 1 << 4)
                            guestPadButton("↓", mask: 1 << 7)
                            guestPadButton("→", mask: 1 << 5)
                            Spacer(minLength: 4)
                            guestPadButton("□", mask: 1 << 2)
                            guestPadButton("△", mask: 1 << 3)
                            guestPadButton("○", mask: 1 << 1)
                            guestPadButton("×", mask: 1 << 0)
                        }
                    }
                }
                .padding(12).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            }
            HStack {
                Text("LIVE CHAT").font(.system(size: 10, weight: .black)).tracking(1.5).foregroundStyle(.white.opacity(0.7))
                Spacer()
                Text("\(messages.count) messages").font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 9) {
                        ForEach(messages) { message in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(message.username).font(.system(size: 10, weight: .bold)).foregroundStyle(.blue)
                                Text(message.message).font(.system(size: 13)).foregroundStyle(.white)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                            .id(message.id)
                        }
                    }
                }
                .onChange(of: messages.count) { _ in
                    if let last = messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            HStack(spacing: 8) {
                TextField("Send a message…", text: $draft)
                    .textFieldStyle(.plain).padding(12)
                    .background(.white.opacity(0.08), in: Capsule())
                    .foregroundStyle(.white)
                Button {
                    let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty else { return }
                    draft = ""
                    Task { try? await service.sendChat(value); messages = await service.fetchChat() }
                } label: {
                    Image(systemName: "paperplane.fill").foregroundStyle(.white)
                        .frame(width: 42, height: 42).background(Color.blue, in: Circle())
                }
            }
        }
        .padding(16)
        .background(Color(red: 0.035, green: 0.045, blue: 0.085))
        .onAppear {
            startPolling()
            Task {
                if let id = service.activeRoomID, let token = try? await service.accessToken() {
                    rtc.connect(roomID: id, token: token, isHost: service.isHost)
                }
            }
        }
        .onDisappear {
            frameTask?.cancel()
            chatTask?.cancel()
        }
    }

    private func guestPadButton(_ title: String, mask: UInt32) -> some View {
        Text(title)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 38, height: 38)
            .background(.white.opacity(0.14), in: Circle())
            .contentShape(Circle())
            .onLongPressGesture(minimumDuration: 0, pressing: { pressing in
                rtc.sendGuestController(buttons: pressing ? mask : 0)
            }, perform: {})
    }

    private func startPolling() {
        chatTask = Task {
            while !Task.isCancelled {
                messages = await service.fetchChat()
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        if !service.isHost {
            frameTask = Task {
                while !Task.isCancelled {
                    if let next = await service.fetchFrame(after: sequence) {
                        image = next.0
                        sequence = next.1
                    }
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        }
    }
}
