import SwiftUI

/// Host-side transient chat controls rendered over the live Remote Play picture.
struct WatchPartyFloatingChatOverlay: View {
    @State private var messages: [WatchPartyMessage] = []
    @State private var seenIDs: Set<String> = []
    @State private var visible = true
    @State private var expanded = true
    @State private var buttonPoint = CGPoint(x: 0, y: 0)
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if expanded && visible {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(messages.suffix(4)) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.username)
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.cyan)
                                Text(item.message)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.white)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 11))
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .frame(maxWidth: min(geometry.size.width * 0.58, 330), alignment: .leading)
                    .position(
                        x: min(max(buttonPoint.x, 110), max(110, geometry.size.width - 110)),
                        y: min(max(buttonPoint.y - 55, 65), max(65, geometry.size.height - 120))
                    )
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                } label: {
                    Image(systemName: expanded ? "bubble.left.and.bubble.right.fill" : "bubble.left.fill")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Color.blue.opacity(0.92), in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.8), lineWidth: 1))
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                }
                .buttonStyle(.plain)
                .position(
                    x: min(max(buttonPoint.x, 26), max(26, geometry.size.width - 26)),
                    y: min(max(buttonPoint.y, 26), max(26, geometry.size.height - 26))
                )
                .gesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            buttonPoint = CGPoint(
                                x: min(max(value.location.x, 26), max(26, geometry.size.width - 26)),
                                y: min(max(value.location.y, 26), max(26, geometry.size.height - 26))
                            )
                        }
                )
            }
            .onAppear {
                if buttonPoint == .zero {
                    buttonPoint = CGPoint(x: geometry.size.width - 34, y: 72)
                }
                startPolling()
            }
            .onDisappear { pollTask?.cancel() }
        }
        .allowsHitTesting(true)
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                let latest = await WatchPartyService.shared.fetchChat()
                let fresh = latest.filter { !seenIDs.contains($0.id) }
                if !fresh.isEmpty {
                    for item in fresh { seenIDs.insert(item.id) }
                    await MainActor.run {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            messages.append(contentsOf: fresh)
                            if messages.count > 8 { messages.removeFirst(messages.count - 8) }
                        }
                    }
                    let ids = Set(fresh.map(\.id))
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    await MainActor.run {
                        withAnimation(.easeOut(duration: 0.35)) {
                            messages.removeAll { ids.contains($0.id) }
                        }
                    }
                } else {
                    try? await Task.sleep(nanoseconds: 900_000_000)
                }
            }
        }
    }
}
