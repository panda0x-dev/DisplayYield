import AppKit
import SwiftUI

/// Displays a sleek floating translucent badge in the center of each active monitor
/// so users with identical dual monitors can immediately tell which screen is which.
@MainActor
final class IdentifyOverlayController {
    static let shared = IdentifyOverlayController()

    private var windows: [NSWindow] = []
    private var dismissTask: Task<Void, Never>?

    private init() {}

    func showOverlays(for displays: [DisplayDevice]) {
        dismissImmediately()

        let activeDisplays = displays.filter(\.isActive)
        for (index, display) in activeDisplays.enumerated() {
            guard let screen = screenForDisplayID(display.displayID) else { continue }

            let cardSize = CGSize(width: 340, height: 150)
            let frame = CGRect(
                x: screen.frame.midX - cardSize.width / 2,
                y: screen.frame.midY - cardSize.height / 2,
                width: cardSize.width,
                height: cardSize.height
            )

            let window = NSWindow(
                contentRect: frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isOpaque = false
            window.backgroundColor = .clear
            window.level = .screenSaver
            window.ignoresMouseEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            window.alphaValue = 0

            let view = IdentifyBadgeView(
                index: index + 1,
                name: display.effectiveName,
                position: display.positionLabel,
                details: "\(display.transportType) · \(display.resolutionSummary)"
            )
            window.contentView = NSHostingView(rootView: view)
            window.orderFrontRegardless()

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                window.animator().alphaValue = 1
            }

            windows.append(window)
        }

        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_300_000_000)
            guard !Task.isCancelled else { return }
            self?.fadeOutAndDismiss()
        }
    }

    private func fadeOutAndDismiss() {
        let current = windows
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.35
            for w in current {
                w.animator().alphaValue = 0
            }
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                for w in current {
                    w.orderOut(nil)
                }
                self?.windows.removeAll()
            }
        })
    }

    private func dismissImmediately() {
        dismissTask?.cancel()
        for w in windows {
            w.orderOut(nil)
        }
        windows.removeAll()
    }

    private func screenForDisplayID(_ id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { screen in
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                return CGDirectDisplayID(num.uint32Value) == id
            }
            return false
        }
    }
}

private struct IdentifyBadgeView: View {
    let index: Int
    let name: String
    let position: String
    let details: String

    var body: some View {
        HStack(spacing: 18) {
            Text("\(index)")
                .font(.system(size: 46, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 72, height: 72)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.14, green: 0.56, blue: 1.0), Color(red: 0.35, green: 0.34, blue: 0.96)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )

            VStack(alignment: .leading, spacing: 5) {
                Text(name)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text(position.uppercased())
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .tracking(1.1)
                    .foregroundStyle(Color(red: 0.45, green: 0.78, blue: 1.0))

                Text(details)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(width: 340, height: 150)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.black.opacity(0.82))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.35), radius: 22, y: 10)
    }
}
