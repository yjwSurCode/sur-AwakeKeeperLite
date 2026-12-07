import AppKit
import SwiftUI

/// The panel shown from the menu bar icon.
struct ControlCenterPanel: View {
    @State private var inhibitor = SleepInhibitor.shared
    @State private var lid = LidCloseController.shared
    @State private var preferences = Preferences.shared
    @State private var displaySleep = DisplaySleepAction.shared
    @State private var launchAtLogin = LaunchAtLogin.shared
    @State private var memoryReclaimer = MemoryReclaimer.shared
    @State private var heavyApps = HeavyAppList.shared
    @State private var selectedHeavyApps: Set<String> = []
    @State private var confirmingForceQuit = false
    @State private var confirmingQuitAndEject = false
    @State private var isRefreshingHeavyApps = false
    @State private var diskSpace = DiskSpaceMonitor.shared
    @State private var cpuTemperature = CPUTemperatureMonitor.shared
    @State private var diskCleaner = DiskCleaner.shared
    @State private var driveEjector = ExternalDriveEjector.shared
    @State private var screenshots = ScreenshotHotkey.shared

    private static let panelWidth: CGFloat = 320
    private static let animation = Animation.spring(response: 0.3, dampingFraction: 1)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                header
                stayAwakeTile
                sleepDisplaysSection
                screenshotSection
                freeMemorySection
                freeDiskSection
                ejectDriveSection
                heavyAppsSection
            }
            footer
        }
        .padding(16)
        .frame(width: Self.panelWidth)
        // The menu bar popover is clear glass. Over a dark window the rows turn dark
        // while the text stays in the light-mode color, so the panel looks dim.
        .background(Color(nsColor: .windowBackgroundColor))
        .background(PanelFocusReset())
        .alert(String(localized: "Force Quit"), isPresented: $confirmingForceQuit) {
            Button(String(localized: "Force Quit"), role: .destructive) {
                let ids = selectedHeavyApps
                heavyApps.forceQuit(ids: ids)
                selectedHeavyApps.removeAll()
                Task { await heavyApps.refresh() }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(forceQuitMessage)
        }
    }

    private func refreshHeavyAppsNow() async {
        guard !isRefreshingHeavyApps else { return }
        isRefreshingHeavyApps = true
        await heavyApps.refresh()
        pruneHeavyAppSelection()
        isRefreshingHeavyApps = false
    }

    private func pruneHeavyAppSelection() {
        selectedHeavyApps.formIntersection(Set(heavyApps.apps.map(\.id)))
    }

    private var forceQuitMessage: String {
        let names = heavyApps.apps.filter { selectedHeavyApps.contains($0.id) }.map(\.name)
        if names.count == 1, let name = names.first {
            return String(localized: "Force quit \(name)? Unsaved changes will be lost.")
        }
        return String(localized: "Force quit \(names.count) apps? Unsaved changes will be lost.")
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 6) {
            Text("Stay Awake")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            // Always laid out so the header keeps its height when the badge is hidden.
            Text("Active")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.accentColor.opacity(0.15), in: Capsule())
                .opacity(stayAwakeIsOn ? 1 : 0)
                .accessibilityHidden(!stayAwakeIsOn)
            Spacer(minLength: 6)
            if let celsius = cpuTemperature.celsius {
                Text(String(localized: "CPU \(celsius)°"))
                    .font(.system(size: 9, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Self.temperatureColor(celsius))
                    .fixedSize()
            }
            if let usage = diskSpace.usage {
                Text(String(localized: "Used \(usage.usedText)/\(usage.totalText)"))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }

    private static func temperatureColor(_ celsius: Int) -> Color {
        switch CPUTemperatureBand(celsius: celsius) {
        case .normal: Color(nsColor: .systemGreen)
        case .warm: Color(nsColor: .systemYellow)
        case .hot: Color(nsColor: .systemRed)
        }
    }

    private var stayAwakeIsOn: Bool {
        inhibitor.isActive || lid.isHoldingAwake
    }

    // MARK: - Stay awake tile

    private var stayAwakeTile: some View {
        ControlTile {
            ForEach(SleepBlockMode.allCases) { mode in
                SleepModeRow(mode: mode, isOn: modeBinding(mode))
                TileDivider()
            }
            LidCloseSection()
            TileDivider()
            durationSection
        }
    }

    private func modeBinding(_ mode: SleepBlockMode) -> Binding<Bool> {
        Binding(
            get: { inhibitor.isActive(mode) },
            set: { enabled in
                withAnimation(Self.animation) {
                    inhibitor.set(mode, enabled: enabled)
                }
            }
        )
    }

    // MARK: - Duration

    private var timerMode: SleepTimerMode {
        SleepTimerMode(minutes: preferences.sleepTimerMinutes)
    }

    private var timerModeBinding: Binding<SleepTimerMode> {
        Binding(
            get: { timerMode },
            set: { mode in
                guard mode != timerMode else { return }
                withAnimation(Self.animation) {
                    preferences.sleepTimerMinutes = mode.initialMinutes
                    inhibitor.timerDidChange()
                }
            }
        )
    }

    private var durationSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: TileMetrics.iconSpacing) {
                durationLabel
                Spacer(minLength: 8)
                Picker(String(localized: "Duration"), selection: timerModeBinding) {
                    ForEach(SleepTimerMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }
            if timerMode == .custom {
                HStack(spacing: 12) {
                    durationField(String(localized: "hours"), value: hoursBinding, range: SleepTimerMode.hourRange)
                    durationField(String(localized: "minutes"), value: minutesBinding, range: SleepTimerMode.minuteRange)
                }
                .padding(.leading, TileMetrics.textIndent)
                .transition(.opacity)
            }
        }
        .tileRowPadding()
    }

    @ViewBuilder
    private var durationLabel: some View {
        if let expiresAt = inhibitor.expiresAt {
            // Re-evaluated every minute so "tomorrow" drops away once midnight passes.
            TimelineView(.everyMinute) { context in
                ControlRowLabel(
                    symbolName: "timer",
                    title: String(localized: "Duration"),
                    subtitle: Self.expiryDescription(for: expiresAt, now: context.date)
                )
            }
        } else {
            ControlRowLabel(symbolName: "timer", title: String(localized: "Duration"))
        }
    }

    private static func expiryDescription(for expiresAt: Date, now: Date) -> String {
        let time = expiresAt.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDate(expiresAt, inSameDayAs: now) {
            return String(localized: "Turns off at \(time)")
        }
        return String(localized: "Turns off tomorrow at \(time)")
    }

    private var hoursBinding: Binding<Int> {
        Binding(
            get: { preferences.sleepTimerMinutes / 60 },
            set: { setCustomDuration(hours: $0, minutes: preferences.sleepTimerMinutes % 60) }
        )
    }

    private var minutesBinding: Binding<Int> {
        Binding(
            get: { preferences.sleepTimerMinutes % 60 },
            set: { setCustomDuration(hours: preferences.sleepTimerMinutes / 60, minutes: $0) }
        )
    }

    private func durationField(_ unit: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        HStack(spacing: 4) {
            TextField(unit, value: value, format: IntegerFormatStyle<Int>(locale: .autoupdatingCurrent))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 36)
            Stepper(unit, value: value, in: range)
                .labelsHidden()
            Text(unit)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .controlSize(.small)
        .fixedSize()
    }

    private func setCustomDuration(hours: Int, minutes: Int) {
        // The fields are only on screen in custom mode; ignore stray writes after leaving it.
        guard preferences.sleepTimerMinutes >= 1 else { return }
        preferences.sleepTimerMinutes = SleepTimerMode.totalMinutes(hours: hours, minutes: minutes)
        inhibitor.timerDidChange()
    }

    // MARK: - Sleep displays

    private var sleepDisplaysSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(Self.animation) {
                    displaySleep.sleepDisplaysNow()
                }
            } label: {
                ControlTile {
                    ControlRowLabel(
                        symbolName: "moon.fill",
                        title: String(localized: "Sleep Displays Now"),
                        subtitle: String(localized: "All displays turn off; background tasks keep running")
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tileRowPadding()
                }
                .contentShape(TileMetrics.shape)
            }
            .buttonStyle(.plain)

            if let error = displaySleep.lastError {
                InlineErrorText(message: error)
            }
        }
    }

    // MARK: - Screenshot

    private var screenshotSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                screenshots.capture()
            } label: {
                ControlTile {
                    HStack(spacing: 8) {
                        ControlRowLabel(
                            symbolName: "camera.viewfinder",
                            title: String(localized: "Screenshot"),
                            subtitle: String(localized: "Drag a region. Copy it, or pin it on screen")
                        )
                        Spacer(minLength: 8)
                        Text("⌘F1")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tileRowPadding()
                }
                .contentShape(TileMetrics.shape)
            }
            .buttonStyle(.plain)

            if let error = screenshots.lastError {
                InlineErrorText(message: error)
            }
        }
    }

    // MARK: - Free memory

    private var freeMemorySection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(Self.animation) {
                    memoryReclaimer.reclaim()
                }
            } label: {
                ControlTile {
                    ControlRowLabel(
                        symbolName: "memorychip",
                        title: String(localized: "Free Memory"),
                        subtitle: memoryReclaimer.isRunning
                            ? (memoryReclaimer.progressText ?? String(localized: "Closing other apps…"))
                            : String(localized: "Force quits other apps. Keeps Docker, Grok Build, RustDesk, and macOS features"),
                        isHighlighted: memoryReclaimer.isRunning
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tileRowPadding()
                }
                .contentShape(TileMetrics.shape)
            }
            .buttonStyle(.plain)
            .disabled(memoryReclaimer.isRunning)

            if let status = memoryReclaimer.statusMessage {
                Text(status)
                    .font(.system(size: 10))
                    .foregroundStyle(Self.reclaimColor(memoryReclaimer.outcome))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static func reclaimColor(_ outcome: MemoryReclaimer.Outcome?) -> Color {
        switch outcome {
        case .smooth: Color.green
        case .stillBusy: Color(nsColor: .systemOrange)
        case .stuck, nil: Color.red
        }
    }

    // MARK: - Free disk

    private var freeDiskSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(Self.animation) {
                    diskCleaner.analyze()
                }
            } label: {
                ControlTile {
                    ControlRowLabel(
                        symbolName: "internaldrive",
                        title: String(localized: "Free Disk Space"),
                        subtitle: diskCleaner.buttonSubtitle,
                        isHighlighted: diskCleaner.isRunning
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tileRowPadding()
                }
                .contentShape(TileMetrics.shape)
            }
            .buttonStyle(.plain)
            .disabled(diskCleaner.phase != .idle)

            if diskCleaner.isRunning {
                diskProgress
            }

            if !diskCleaner.choices.isEmpty {
                diskChoiceList
                if diskCleaner.phase == .choosing {
                    Button {
                        withAnimation(Self.animation) {
                            diskCleaner.cleanSelected()
                        }
                    } label: {
                        Text(diskCleaner.cleanButtonTitle)
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(diskCleaner.selectedIDs.isEmpty)
                }
            }

            if let note = diskCleaner.skippedNote, diskCleaner.phase == .choosing {
                Text(note)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let status = diskCleaner.statusMessage, diskCleaner.phase == .idle {
                Text(status)
                    .font(.system(size: 10))
                    .foregroundStyle(diskCleaner.didFreeSpace ? Color.green : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var diskProgress: some View {
        VStack(alignment: .leading, spacing: 4) {
            if diskCleaner.phase == .cleaning {
                ProgressView(value: diskCleaner.fractionComplete, total: 1)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                    .tint(Color.accentColor)
                    .animation(.linear(duration: 0.25), value: diskCleaner.fractionComplete)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                    .tint(Color.accentColor)
            }
            if diskCleaner.progressAmounts != nil || diskCleaner.activityText != nil {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let activity = diskCleaner.activityText {
                        Text(activity)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Spacer(minLength: 0)
                    }
                    if let amounts = diskCleaner.progressAmounts {
                        Text(amounts)
                            .fixedSize()
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var diskChoiceList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(String(localized: "Can be removed"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    withAnimation(Self.animation) {
                        diskCleaner.analyze()
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(diskCleaner.isRunning)
                .help(String(localized: "Refresh"))
                .accessibilityLabel(String(localized: "Refresh"))
            }

            ControlTile {
                ForEach(Array(diskCleaner.choices.enumerated()), id: \.element.id) { index, choice in
                    Button {
                        withAnimation(Self.animation) {
                            diskCleaner.toggle(choice.id)
                        }
                    } label: {
                        diskChoiceRow(choice)
                    }
                    .buttonStyle(.plain)
                    .disabled(diskCleaner.phase != .choosing)
                    if index < diskCleaner.choices.count - 1 {
                        TileDivider(leadingInset: 12)
                    }
                }
            }
        }
    }

    private func diskChoiceRow(_ choice: DiskCleaner.Choice) -> some View {
        let selected = diskCleaner.isSelected(choice.id)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(choice.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(choice.detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(DiskByteFormat.string(from: choice.bytes))
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 13))
                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(selected ? Color.accentColor.opacity(0.12) : Color.clear)
        .contentShape(Rectangle())
    }

    // MARK: - Eject external drive

    private var ejectDriveSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(Self.animation) {
                    driveEjector.eject()
                }
            } label: {
                ControlTile {
                    ControlRowLabel(
                        symbolName: "eject.fill",
                        title: String(localized: "Eject External Drive"),
                        subtitle: driveEjector.subtitle,
                        isHighlighted: driveEjector.isRunning
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tileRowPadding()
                }
                .contentShape(TileMetrics.shape)
            }
            .buttonStyle(.plain)
            .disabled(driveEjector.isRunning)

            if let status = driveEjector.statusMessage {
                Text(status)
                    .font(.system(size: 10))
                    .foregroundStyle(
                        driveEjector.didEject
                            ? Color.green
                            : (driveEjector.showsAsError ? Color.red : Color.secondary)
                    )
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !driveEjector.quittableBlockers.isEmpty, !driveEjector.isRunning {
                Button {
                    confirmingQuitAndEject = true
                } label: {
                    Text(driveEjector.quitButtonTitle)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(.red)
            }
        }
        .alert(String(localized: "Quit and Eject"), isPresented: $confirmingQuitAndEject) {
            Button(String(localized: "Quit and Eject"), role: .destructive) {
                withAnimation(Self.animation) {
                    driveEjector.quitBlockersAndEject()
                }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(driveEjector.quitConfirmation)
        }
    }

    // MARK: - Heavy apps

    private var heavyAppsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Apps using over 500 MB")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    Task { await refreshHeavyAppsNow() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(isRefreshingHeavyApps)
                .help(String(localized: "Refresh"))
                .accessibilityLabel(String(localized: "Refresh"))
            }

            ControlTile {
                if !heavyApps.hasLoaded {
                    Text("Checking memory…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .tileRowPadding()
                } else if heavyApps.apps.isEmpty {
                    Text("No app is using more than 500 MB")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .tileRowPadding()
                } else {
                    ForEach(Array(heavyApps.apps.enumerated()), id: \.element.id) { index, app in
                        Button {
                            if selectedHeavyApps.contains(app.id) {
                                selectedHeavyApps.remove(app.id)
                            } else {
                                selectedHeavyApps.insert(app.id)
                            }
                        } label: {
                            heavyAppRow(app)
                        }
                        .buttonStyle(.plain)
                        if index < heavyApps.apps.count - 1 {
                            TileDivider(leadingInset: 12)
                        }
                    }
                }
            }

            if let error = heavyApps.lastError {
                InlineErrorText(message: error)
            }

            Button {
                confirmingForceQuit = true
            } label: {
                Text("Force Quit")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(.red)
            .disabled(selectedHeavyApps.isEmpty)
        }
        // The list refreshes every few seconds; an app that quit on its own must not stay selected.
        .onChange(of: heavyApps.apps) {
            pruneHeavyAppSelection()
        }
    }

    private func heavyAppRow(_ app: HeavyApp) -> some View {
        let selected = selectedHeavyApps.contains(app.id)
        return HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundlePath))
                .resizable()
                .frame(width: 16, height: 16)
            Text(app.name)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(MemoryByteFormat.string(from: app.bytes))
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 13))
                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(selected ? Color.accentColor.opacity(0.12) : Color.clear)
        .contentShape(Rectangle())
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            TileDivider(leadingInset: 0)

            VStack(alignment: .leading, spacing: 5) {
                settingToggle(
                    String(localized: "Open at Login"),
                    isOn: Binding(
                        get: { launchAtLogin.isEnabled },
                        set: { launchAtLogin.setEnabled($0) }
                    )
                )
                if let error = launchAtLogin.lastError {
                    InlineErrorText(message: error)
                } else if launchAtLogin.needsApproval {
                    Button {
                        launchAtLogin.openLoginItemsSettings()
                    } label: {
                        Text("Allow it under Login Items in System Settings")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(nsColor: .systemOrange))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            settingToggle(
                String(localized: "Show Icon in Dock"),
                isOn: Binding(
                    get: { preferences.showDockIcon },
                    set: { show in
                        preferences.showDockIcon = show
                        AppDelegate.applyDockIconPolicy(showDockIcon: show)
                    }
                )
            )

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Text("Quit \(AppInfo.displayName)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func settingToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12))
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }
}

/// Closed-lid row: the switch asks before changing `SleepDisabled`, then shows whether it is
/// holding the Mac awake or paused on battery.
private struct LidCloseSection: View {
    @State private var lid = LidCloseController.shared
    @State private var pendingConfirm = false

    private static let animation = Animation.spring(response: 0.3, dampingFraction: 1)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: TileMetrics.iconSpacing) {
                ControlRowLabel(
                    symbolName: "laptopcomputer",
                    title: String(localized: "Keep Running with Lid Closed"),
                    subtitle: subtitle,
                    isHighlighted: lid.isHoldingAwake
                )
                Spacer(minLength: 8)
                Toggle(String(localized: "Keep Running with Lid Closed"), isOn: lidBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled(lid.isBusy)
            }

            if lid.isBusy {
                Text("Asking for administrator approval…")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.leading, TileMetrics.textIndent)
            } else if pendingConfirm && !lid.isEnabled {
                confirm
            } else {
                warning
            }

            if let notice = lid.notice {
                secondaryNote(notice)
            }

            if lid.isEnabled, lid.restoreCount > 0 {
                secondaryNote(String(localized: "Other software turned this off \(lid.restoreCount) times. Each time it was put back."))
            }

            if let error = lid.lastError {
                InlineErrorText(message: error)
                    .padding(.leading, TileMetrics.textIndent)
            }

            optionRow(
                title: String(localized: "Keep Running on Battery"),
                detail: batteryDetail,
                isOn: Binding(
                    get: { lid.keepsRunningOnBattery },
                    set: { lid.setKeepOnBattery($0) }
                ),
                isDisabled: lid.isBusy || !lid.passwordlessEnabled
            )

            optionRow(
                title: String(localized: "No Password Next Time"),
                detail: lid.passwordlessEnabled
                    ? String(localized: "Approved once. This switch needs no password.")
                    : String(localized: "Approve once. Then switching, pausing on battery, and resuming need no password."),
                isOn: passwordlessBinding,
                isDisabled: lid.isBusy
            )
        }
        .tileRowPadding()
        .onChange(of: lid.isEnabled) { _, isOn in
            if isOn { pendingConfirm = false }
        }
    }

    private var subtitle: String {
        guard lid.isEnabled, !lid.isHoldingAwake else {
            return String(localized: "Tasks keep running after the lid closes")
        }
        switch lid.pauseReason {
        case .onBattery:
            return String(localized: "Paused on battery. Resumes when plugged in")
        case .lowBattery:
            return String(localized: "Battery low, so sleep is allowed. Resumes at 15% or when plugged in")
        case nil:
            return String(localized: "Tasks keep running after the lid closes")
        }
    }

    private var warningText: String {
        if !lid.passwordlessEnabled {
            return String(localized: "Heat and battery risk. Keep it plugged in.")
        }
        if lid.keepsRunningOnBattery {
            return String(localized: "Heat and battery risk. Pauses at 10% battery.")
        }
        return String(localized: "Cooling is limited with the lid closed. Unplugging pauses it.")
    }

    private var batteryDetail: String {
        if !lid.passwordlessEnabled {
            return String(localized: "Turn on No Password Next Time first.")
        }
        return lid.keepsRunningOnBattery
            ? String(localized: "Stays on until the battery reaches 10%.")
            : String(localized: "Unplugging pauses it. Plugging in resumes it.")
    }

    private func secondaryNote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, TileMetrics.textIndent)
    }

    private var lidBinding: Binding<Bool> {
        Binding(
            get: { lid.isEnabled || pendingConfirm },
            set: { enabled in
                withAnimation(Self.animation) {
                    lid.dismissError()
                    if enabled {
                        if !lid.isEnabled { pendingConfirm = true }
                    } else {
                        pendingConfirm = false
                        if lid.isEnabled {
                            Task { await lid.setEnabled(false) }
                        }
                    }
                }
            }
        )
    }

    private var warning: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 9))
                .foregroundStyle(Color(nsColor: .systemOrange))
            Text(warningText)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, TileMetrics.textIndent)
        .accessibilityElement(children: .combine)
    }

    private var confirm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("With the lid closed, the Mac will not sleep and tasks keep running. Cooling is limited, so keep it plugged in. Turning this off or quitting restores sleep. The duration timer does not.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(String(localized: "Cancel")) {
                    withAnimation(Self.animation) { pendingConfirm = false }
                }
                .controlSize(.small)
                Button(String(localized: "Turn On")) {
                    Task {
                        let turnedOn = await lid.setEnabled(true)
                        if !turnedOn {
                            withAnimation(Self.animation) { pendingConfirm = false }
                        }
                    }
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(lid.isBusy)
            }
        }
        .padding(.leading, TileMetrics.textIndent)
    }

    private func optionRow(title: String, detail: String, isOn: Binding<Bool>, isDisabled: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Text(detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(isDisabled)
        }
        .padding(.leading, TileMetrics.textIndent)
        .padding(.top, 2)
    }

    private var passwordlessBinding: Binding<Bool> {
        Binding(
            get: { lid.passwordlessEnabled },
            set: { enabled in
                guard enabled != lid.passwordlessEnabled else { return }
                Task { await lid.setPasswordless(enabled) }
            }
        )
    }
}
