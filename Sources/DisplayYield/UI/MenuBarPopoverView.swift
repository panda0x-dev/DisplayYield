import SwiftUI

enum PopoverTab: Equatable {
    case displays
    case settings
}

@MainActor
final class PopoverUIState: ObservableObject {
    @Published var activeTab: PopoverTab = .displays
    @Published var editingUUID: String?
    @Published var draftName: String = ""

    func resetTransientState() {
        editingUUID = nil
        draftName = ""
        activeTab = .displays
    }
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
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Divider()

            Group {
                if uiState.activeTab == .displays {
                    displaysTabContent
                } else {
                    settingsTabContent
                }
            }
            .padding(14)

            Divider()

            footerView
        }
        .frame(width: 376)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor))
        .animation(.easeInOut(duration: 0.18), value: manager.statusBanner)
        .animation(.easeInOut(duration: 0.18), value: uiState.activeTab)
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: manager.hasAnyYieldedDisplay
                                ? [Color(red: 0.98, green: 0.50, blue: 0.14), Color(red: 0.90, green: 0.30, blue: 0.16)]
                                : [Color(red: 0.15, green: 0.50, blue: 0.98), Color(red: 0.38, green: 0.34, blue: 0.95)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 32, height: 32)
                    .shadow(color: (manager.hasAnyYieldedDisplay ? Color.orange : Color.blue).opacity(0.28), radius: 6, y: 2)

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

            if uiState.activeTab == .displays {
                Button {
                    IdentifyOverlayController.shared.showOverlays(for: manager.displays)
                } label: {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 12.5, weight: .medium))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Flash display numbers on each active monitor")

                Button {
                    manager.refreshDisplays(probeDDC: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Rescan displays & DDC/CI inputs")
            } else {
                Button {
                    uiState.activeTab = .displays
                } label: {
                    Label("Back", systemImage: "chevron.left")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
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
        return active == 1 ? "1 active display on Mac" : "\(active) active displays on Mac"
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
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(color.opacity(0.12))
    }

    // MARK: - Displays Tab

    private var displaysTabContent: some View {
        VStack(spacing: 12) {
            if manager.displays.count >= 2 {
                deskMinimapView
            }

            if manager.displays.isEmpty {
                emptyStateView
            } else {
                VStack(spacing: 10) {
                    ForEach(Array(manager.displays.enumerated()), id: \.element.id) { index, display in
                        displayCard(display, index: index + 1)
                    }
                }
            }

            if manager.hasAnyYieldedDisplay {
                restoreAllButton
            }
        }
    }

    // MARK: - Interactive Desk Minimap

    private var deskMinimapView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("DESK LAYOUT")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .tracking(0.8)
                Spacer()
                Text("Click a screen to toggle")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 8) {
                ForEach(Array(manager.displays.enumerated()), id: \.element.id) { index, display in
                    minimapTile(display, index: index + 1)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.035))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.primary.opacity(0.06), lineWidth: 1)
                )
        )
    }

    private func minimapTile(_ display: DisplayDevice, index: Int) -> some View {
        let canToggle = !display.isActive || manager.canYield(display)
        let isStarred = manager.quickTargetUUID == display.uuid

        return Button {
            guard canToggle else { return }
            manager.toggleDisplay(display)
        } label: {
            VStack(spacing: 4) {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: display.isActive
                                    ? [Color(red: 0.14, green: 0.44, blue: 0.92).opacity(0.88), Color(red: 0.28, green: 0.25, blue: 0.78).opacity(0.88)]
                                    : [Color(red: 0.90, green: 0.42, blue: 0.12).opacity(0.88), Color(red: 0.68, green: 0.24, blue: 0.12).opacity(0.88)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(height: 46)
                        .overlay(
                            VStack(spacing: 2) {
                                Text(display.isActive ? "macOS" : "PC")
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                Text(display.shortPosition)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.82))
                            }
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(Color.white.opacity(0.22), lineWidth: 1)
                        )

                    if isStarred {
                        Image(systemName: "star.fill")
                            .font(.system(size: 8.5))
                            .foregroundStyle(.yellow)
                            .padding(4)
                    }
                }

                Text("\(index) · \(display.connectionBadge)")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .opacity(canToggle ? 1.0 : 0.72)
        }
        .buttonStyle(.plain)
        .disabled(!canToggle)
        .help(display.isActive
              ? (canToggle ? "Click to yield \(display.effectiveName) to PC" : "Last active display (safety guard)")
              : "Click to reclaim \(display.effectiveName) back to Mac")
    }

    // MARK: - Display Card

    private func displayCard(_ display: DisplayDevice, index: Int) -> some View {
        let isQuickTarget = manager.quickTargetUUID == display.uuid
        let canYield = manager.canYield(display)
        let isBusy = manager.busyUUID == display.uuid

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                // Numbered status icon
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(display.isActive ? Color.accentColor.opacity(0.13) : Color.orange.opacity(0.15))
                        .frame(width: 34, height: 34)

                    if display.isActive {
                        Text("\(index)")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Image(systemName: "moon.zzz.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.orange)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    if uiState.editingUUID == display.uuid {
                        HStack(spacing: 5) {
                            TextField("Display name (e.g. Win PC)", text: $uiState.draftName)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12))
                                .onSubmit { commitRename(display.uuid) }

                            Button {
                                commitRename(display.uuid)
                            } label: {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .bold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .help("Save name")

                            Button {
                                uiState.editingUUID = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Cancel")
                        }
                    } else {
                        HStack(spacing: 6) {
                            Text(display.effectiveName)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)

                            statusPill(
                                text: display.isActive ? "On Mac" : "Yielded",
                                color: display.isActive ? .green : .orange
                            )

                            Button {
                                uiState.draftName = display.customName ?? display.productName
                                uiState.editingUUID = display.uuid
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary.opacity(0.8))
                            }
                            .buttonStyle(.plain)
                            .help("Rename display")
                        }

                        // Single clean metadata line
                        HStack(spacing: 5) {
                            Text(displayMetadataLine(display))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            if manager.hasDuplicateModelNames, let serial = display.shortSerial {
                                Text(serial)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                // Quick shortcut star button
                Button {
                    manager.quickTargetUUID = display.uuid
                } label: {
                    Image(systemName: isQuickTarget ? "star.fill" : "star")
                        .font(.system(size: 12.5))
                        .foregroundStyle(isQuickTarget ? .yellow : .secondary.opacity(0.45))
                }
                .buttonStyle(.plain)
                .help(isQuickTarget ? "Starred for Quick Hotkey (⌃⌥⌘W)" : "Set as Quick Hotkey target (⌃⌥⌘W)")
            }

            // Action Controls
            HStack(spacing: 8) {
                if display.isActive {
                    Button {
                        manager.yieldDisplay(display)
                    } label: {
                        HStack(spacing: 6) {
                            if isBusy {
                                ProgressView()
                                    .controlSize(.small)
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: canYield ? "power" : "lock.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            Text(canYield ? yieldButtonLabel(for: display) : "Last Active")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(canYield ? Color(red: 0.90, green: 0.42, blue: 0.14) : .gray)
                    .disabled(!canYield || isBusy)
                    .help(canYield
                          ? "Cut macOS video signal so this monitor wakes on your Windows PC"
                          : "Safety guard prevents disabling the only active display")

                    if display.hasDDCService {
                        Menu {
                            Section("Switch Input + Cut Mac Signal") {
                                ForEach(DDCInputSource.allCases) { input in
                                    Button {
                                        manager.setPreferredInput(input, for: display.uuid)
                                        manager.yieldDisplay(display, switchInputFirst: input)
                                    } label: {
                                        let suffix = display.currentDDCInput == input ? " (Current)" : ""
                                        Text("\(input.label)\(suffix) & Yield")
                                    }
                                    .disabled(!canYield || isBusy)
                                }
                            }
                            Divider()
                            Section("Switch Monitor Input Only (DDC/CI)") {
                                ForEach(DDCInputSource.allCases) { input in
                                    Button {
                                        manager.switchDDCInput(for: display, to: input)
                                    } label: {
                                        if display.currentDDCInput == input {
                                            Label("\(input.label) (Current)", systemImage: "checkmark")
                                        } else {
                                            Text(input.label)
                                        }
                                    }
                                    .disabled(isBusy)
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.left.arrow.right")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(display.currentDDCInput?.shortLabel ?? "Input")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                        }
                        .menuStyle(.borderedButton)
                        .fixedSize()
                        .help("Switch monitor input via DDC/CI (DisplayPort / HDMI / USB-C)")
                    }
                } else {
                    Button {
                        manager.reclaimDisplay(display)
                    } label: {
                        HStack(spacing: 6) {
                            if isBusy {
                                ProgressView()
                                    .controlSize(.small)
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "arrow.uturn.backward.circle.fill")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            Text("Reclaim to Mac")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.accentColor)
                    .disabled(isBusy)
                    .help("Restore macOS video signal to this monitor")
                }
            }
        }
        .padding(12)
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

    private func yieldButtonLabel(for display: DisplayDevice) -> String {
        if manager.autoSwitchDDCBeforeYield && display.hasDDCService {
            let target = manager.preferredInput(for: display.uuid)
            return "Switch \(target.shortLabel) & Yield"
        }
        return "Yield to PC"
    }

    private func displayMetadataLine(_ display: DisplayDevice) -> String {
        var parts: [String] = []
        if !display.positionLabel.isEmpty {
            parts.append(display.positionLabel)
        }
        parts.append(display.connectionBadge)
        if display.isActive {
            parts.append(display.resolutionSummary)
        } else {
            parts.append("Signal off")
        }
        return parts.joined(separator: " · ")
    }

    private func statusPill(text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 5.5, height: 5.5)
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

    private var restoreAllButton: some View {
        Button {
            manager.restoreAllDisplays()
        } label: {
            HStack {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 12))
                Text("Restore All Displays to Mac")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("⌃⌥⌘R")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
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
        .padding(.vertical, 24)
    }

    // MARK: - Settings Tab

    private var settingsTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsGroup(title: "GENERAL") {
                Toggle("Launch DisplayYield at Login", isOn: Binding(
                    get: { manager.launchAtLogin },
                    set: { manager.setLaunchAtLogin($0) }
                ))
                .font(.system(size: 12))

                Toggle("Restore yielded displays on Quit", isOn: $manager.restoreOnQuit)
                    .font(.system(size: 12))
            }

            settingsGroup(title: "DDC/CI AUTOMATION") {
                Toggle("Auto-switch monitor input before Yield", isOn: $manager.autoSwitchDDCBeforeYield)
                    .font(.system(size: 12))

                if manager.autoSwitchDDCBeforeYield {
                    HStack {
                        Text("Default Windows PC Input")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $manager.defaultPCInput) {
                            ForEach(DDCInputSource.allCases) { input in
                                Text(input.label).tag(input)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 132)
                    }
                }
            }

            settingsGroup(title: "GLOBAL HOTKEYS") {
                Toggle("Enable Global Hotkeys", isOn: $manager.globalHotkeysEnabled)
                    .font(.system(size: 12))

                if manager.globalHotkeysEnabled {
                    VStack(spacing: 5) {
                        hotkeyRow(label: "Yield / Reclaim starred (★) display", keys: "⌃⌥⌘W")
                        hotkeyRow(label: "Restore all displays to Mac", keys: "⌃⌥⌘R")
                    }
                    .padding(.top, 2)
                }
            }

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "lightbulb.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.yellow)
                    .padding(.top, 1)
                Text("Tip: Enable Auto Input Switch (and DDC/CI) in your monitor's OSD menu for instant handoff to your Windows PC.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.yellow.opacity(0.08))
            )
        }
    }

    private func settingsGroup<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .tracking(0.8)

            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.primary.opacity(0.07), lineWidth: 1)
                    )
            )
        }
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
                uiState.activeTab = (uiState.activeTab == .displays) ? .settings : .displays
            } label: {
                Label(
                    uiState.activeTab == .displays ? "Settings" : "Displays",
                    systemImage: uiState.activeTab == .displays ? "gearshape" : "display.2"
                )
                .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(uiState.activeTab == .settings ? Color.accentColor : .secondary)

            Spacer()

            Text("v1.1.0")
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
