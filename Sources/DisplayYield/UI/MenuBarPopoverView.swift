import SwiftUI

@MainActor
final class PopoverUIState: ObservableObject {
    @Published var showSettings = false
    @Published var editingUUID: String?
    @Published var draftName: String = ""
}

struct MenuBarPopoverView: View {
    @ObservedObject var manager: DisplayManager
    @ObservedObject var uiState: PopoverUIState

    let onQuit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            headerView

            if let banner = manager.statusBanner {
                bannerView(banner)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            Divider()

            ScrollView {
                VStack(spacing: 10) {
                    if manager.displays.isEmpty {
                        emptyStateView
                    } else {
                        ForEach(Array(manager.displays.enumerated()), id: \.element.id) { index, display in
                            displayCard(display, index: index + 1)
                        }
                    }

                    if manager.hasAnyYieldedDisplay {
                        restoreAllButton
                    }

                    if uiState.showSettings {
                        settingsPanel
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .padding(12)
            }
            .frame(maxHeight: 460)

            Divider()

            footerView
        }
        .frame(width: 356)
        .background(Color(nsColor: .windowBackgroundColor))
        .animation(.easeInOut(duration: 0.18), value: manager.statusBanner)
        .animation(.easeInOut(duration: 0.18), value: uiState.showSettings)
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: manager.hasAnyYieldedDisplay
                                ? [Color.orange, Color(red: 0.94, green: 0.36, blue: 0.18)]
                                : [Color(red: 0.13, green: 0.52, blue: 1.0), Color(red: 0.36, green: 0.33, blue: 0.95)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 30, height: 30)

                Image(systemName: manager.hasAnyYieldedDisplay ? "display.2" : "display")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text("DisplayYield")
                    .font(.system(size: 13.5, weight: .semibold))
                Text(headerSubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                IdentifyOverlayController.shared.showOverlays(for: manager.displays)
            } label: {
                Image(systemName: "viewfinder")
                    .font(.system(size: 12.5, weight: .medium))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Identify active displays on screen")

            Button {
                manager.refreshDisplays()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Rescan connected displays")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var headerSubtitle: String {
        let active = manager.activeDisplayCount
        let yielded = manager.yieldedDisplayCount
        if yielded > 0 {
            return "\(active) on Mac · \(yielded) yielded to PC"
        }
        return active == 1 ? "1 active display" : "\(active) active displays on Mac"
    }

    // MARK: - Banner

    private func bannerView(_ banner: StatusBanner) -> some View {
        let color: Color = {
            switch banner.kind {
            case .info: return .blue
            case .success: return .green
            case .warning: return .orange
            case .error: return .red
            }
        }()
        let icon: String = {
            switch banner.kind {
            case .info: return "info.circle.fill"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            }
        }()

        return HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(color)
            Text(banner.message)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(color.opacity(0.12))
    }

    // MARK: - Display Card

    private func displayCard(_ display: DisplayDevice, index: Int) -> some View {
        let isQuickTarget = manager.quickTargetUUID == display.uuid
        let canYield = manager.canYield(display)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                // Status & index pill
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(display.isActive ? Color.accentColor.opacity(0.14) : Color.orange.opacity(0.16))
                        .frame(width: 34, height: 34)

                    Image(systemName: display.isBuiltIn ? "laptopcomputer" : (display.isActive ? "display" : "moon.zzz.fill"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(display.isActive ? Color.accentColor : Color.orange)
                }

                VStack(alignment: .leading, spacing: 3) {
                    if uiState.editingUUID == display.uuid {
                        HStack(spacing: 6) {
                            TextField("Custom name (e.g. Win PC)", text: $uiState.draftName)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12))
                                .onSubmit { commitRename(display.uuid) }

                            Button("Save") {
                                commitRename(display.uuid)
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                        }
                    } else {
                        HStack(spacing: 5) {
                            Text(display.effectiveName)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)

                            Button {
                                uiState.draftName = display.customName ?? display.productName
                                uiState.editingUUID = display.uuid
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Rename display")
                        }
                    }

                    HStack(spacing: 5) {
                        statusPill(
                            text: display.isActive ? "On Mac" : "Yielded",
                            color: display.isActive ? .green : .orange
                        )

                        if !display.positionLabel.isEmpty {
                            metaTag(display.positionLabel)
                        }

                        if !display.transportType.isEmpty {
                            metaTag(display.transportType)
                        }
                    }

                    HStack(spacing: 6) {
                        Text(display.resolutionSummary)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)

                        if let serial = display.shortSerial {
                            Text(serial)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                Spacer(minLength: 4)

                // Quick shortcut star button
                Button {
                    manager.quickTargetUUID = display.uuid
                } label: {
                    Image(systemName: isQuickTarget ? "star.fill" : "star")
                        .font(.system(size: 12))
                        .foregroundStyle(isQuickTarget ? .yellow : .secondary.opacity(0.6))
                }
                .buttonStyle(.plain)
                .help(isQuickTarget ? "Assigned to Quick Hotkey (⌃⌥⌘W)" : "Assign to Quick Hotkey (⌃⌥⌘W)")
            }

            // Action Controls
            HStack(spacing: 8) {
                if display.isActive {
                    Button {
                        manager.yieldDisplay(display)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: canYield ? "power" : "lock.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(canYield ? "Yield to PC" : "Last Active")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(canYield ? Color(red: 0.90, green: 0.42, blue: 0.14) : .gray)
                    .disabled(!canYield)
                    .help(canYield
                          ? "Cut macOS video signal so this monitor wakes on your Windows PC"
                          : "Safety guard prevents disabling the only active display")

                    if display.hasDDCService {
                        Menu {
                            Section("Switch Input + Cut Mac Signal") {
                                ForEach(DDCInputSource.allCases) { input in
                                    Button("Switch to \(input.label) & Yield") {
                                        manager.setPreferredInput(input, for: display.uuid)
                                        manager.yieldDisplay(display, switchInputFirst: input)
                                    }
                                    .disabled(!canYield)
                                }
                            }
                            Divider()
                            Section("Switch Monitor Input Only (DDC/CI)") {
                                ForEach(DDCInputSource.allCases) { input in
                                    Button(input.label) {
                                        manager.switchDDCInput(for: display, to: input)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.left.arrow.right")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("Input")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                        }
                        .menuStyle(.borderedButton)
                        .fixedSize()
                        .help("Send DDC/CI input switch command (DisplayPort / HDMI / USB-C)")
                    }
                } else {
                    Button {
                        manager.reclaimDisplay(display)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.uturn.backward.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Reclaim to Mac")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.accentColor)
                    .help("Restore macOS video signal to this monitor")
                }
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(
                            display.isActive
                                ? Color.primary.opacity(0.08)
                                : Color.orange.opacity(0.45),
                            lineWidth: 1
                        )
                )
        )
    }

    private func statusPill(text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            Capsule().fill(color.opacity(0.14))
        )
    }

    private func metaTag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(Color.primary.opacity(0.06))
            )
    }

    // MARK: - Restore All & Empty State

    private var restoreAllButton: some View {
        Button {
            manager.restoreAllDisplays()
        } label: {
            HStack {
                Image(systemName: "sparkles.rectangle.stack")
                Text("Restore All Displays to Mac")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("⌃⌥⌘R")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity)
    }

    private var emptyStateView: some View {
        VStack(spacing: 8) {
            Image(systemName: "display.trianglebadge.exclamationmark")
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
            Text("No Displays Detected")
                .font(.system(size: 13, weight: .semibold))
            Text("Click refresh to rescan connected monitors.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    // MARK: - Settings Panel

    private var settingsPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("PREFERENCES")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .tracking(0.8)

            Toggle("Launch DisplayYield at Login", isOn: Binding(
                get: { manager.launchAtLogin },
                set: { manager.setLaunchAtLogin($0) }
            ))
            .font(.system(size: 12))

            Toggle("Restore yielded displays on Quit", isOn: $manager.restoreOnQuit)
                .font(.system(size: 12))

            Toggle("Enable Global Hotkeys", isOn: $manager.globalHotkeysEnabled)
                .font(.system(size: 12))

            if manager.globalHotkeysEnabled {
                VStack(alignment: .leading, spacing: 4) {
                    hotkeyRow(label: "Yield / Reclaim starred display", keys: "⌃⌥⌘W")
                    hotkeyRow(label: "Restore all displays", keys: "⌃⌥⌘R")
                }
                .padding(.top, 2)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    private func hotkeyRow(label: String, keys: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Text(keys)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                )
        }
    }

    // MARK: - Footer

    private var footerView: some View {
        HStack {
            Button {
                uiState.showSettings.toggle()
            } label: {
                Label("Settings", systemImage: uiState.showSettings ? "gearshape.fill" : "gearshape")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(uiState.showSettings ? Color.accentColor : .secondary)

            Spacer()

            Text("v1.0.0")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.tertiary)

            Spacer()

            Button {
                onQuit()
            } label: {
                Label("Quit", systemImage: "power")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func commitRename(_ uuid: String) {
        manager.setCustomName(uiState.draftName, for: uuid)
        uiState.editingUUID = nil
    }
}
