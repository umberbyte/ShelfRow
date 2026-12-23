import SwiftUI

/// Which exchanges with iCloud have begun and not yet ended.
nonisolated struct CloudExchanges: Equatable, Sendable {
    private var open: Set<UUID> = []

    var isActive: Bool { !open.isEmpty }

    mutating func record(_ id: UUID, hasEnded: Bool) {
        if hasEnded {
            open.remove(id)
        } else {
            open.insert(id)
        }
    }

    mutating func removeAll() { open.removeAll() }
}

/// What the lamp has to say.
nonisolated enum SyncLampStatus: Equatable, Sendable {
    case idle
    /// iCloud is sending or receiving.
    case syncing
    /// What arrived is being brought into the list.
    case updating

    init(isExchanging: Bool, isReadingLibrary: Bool) {
        self = isExchanging ? .syncing : (isReadingLibrary ? .updating : .idle)
    }

    var isLit: Bool { self != .idle }

    var text: String {
        switch self {
        case .idle: ""
        case .syncing: "同期中"
        case .updating: "一覧を更新中"
        }
    }

    var explanation: String {
        switch self {
        case .idle: "同期していません"
        case .syncing: "iCloudと同期しています"
        case .updating: "変更を一覧に反映しています"
        }
    }
}

/// A red LED beside the settings button, lit while the library is being synced.
///
/// A view of its own, so that a sync starting and stopping redraws this and not
/// the window around it.
struct SyncLampView: View {
    @Environment(CloudAccountMonitor.self) private var cloudAccount
    let isReadingLibrary: Bool
    let metrics: DisplayMetrics
    let textColor: Color

    private var status: SyncLampStatus {
        SyncLampStatus(isExchanging: cloudAccount.isExchanging, isReadingLibrary: isReadingLibrary)
    }

    var body: some View {
        HStack(spacing: metrics.space(7)) {
            SyncLamp(isLit: status.isLit, diameter: metrics.size(11))
            if status.isLit {
                Text(status.text)
                    .font(metrics.font(12, weight: .medium))
                    .foregroundStyle(textColor)
                    .lineLimit(1)
                    .transition(.opacity)
            }
        }
        .padding(.leading, metrics.space(4))
        .animation(.easeInOut(duration: 0.25), value: status)
        .help(status.explanation)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("同期状態")
        .accessibilityValue(status.explanation)
    }
}

/// The LED itself: a dark lens when off, a glowing one that breathes when on.
struct SyncLamp: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isLit: Bool
    let diameter: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(
                    colors: [Color(red: 0.42, green: 0.12, blue: 0.12), Color(red: 0.2, green: 0.05, blue: 0.05)],
                    center: .topLeading, startRadius: 0, endRadius: diameter
                ))
            if isLit {
                if reduceMotion {
                    glow
                } else {
                    glow.phaseAnimator([1.0, 0.35]) { view, brightness in
                        view.opacity(brightness)
                    } animation: { _ in .easeInOut(duration: 0.7) }
                }
            }
            // The light caught on the lens, which is what makes it a lamp
            // rather than a dot.
            Ellipse()
                .fill(.white.opacity(isLit ? 0.65 : 0.25))
                .frame(width: diameter * 0.4, height: diameter * 0.24)
                .offset(x: -diameter * 0.12, y: -diameter * 0.24)
        }
        .frame(width: diameter, height: diameter)
        .overlay(Circle().stroke(.black.opacity(0.45), lineWidth: 0.8))
        .padding(diameter * 0.35)
    }

    private var glow: some View {
        Circle()
            .fill(RadialGradient(
                colors: [Color(red: 1, green: 0.55, blue: 0.48), Color(red: 1, green: 0.1, blue: 0.08)],
                center: .center, startRadius: 0, endRadius: diameter * 0.55
            ))
            .shadow(color: .red.opacity(0.9), radius: diameter * 0.3)
            .shadow(color: .red.opacity(0.6), radius: diameter * 0.7)
    }
}
