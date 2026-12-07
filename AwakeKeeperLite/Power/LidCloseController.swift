import AppKit
import IOKit
import IOKit.ps
import Observation
import notify

/// Keeps the Mac from sleeping when the lid is closed by setting `SleepDisabled`
/// (`pmset -a disablesleep`). Closing the lid is a separate path from the idle-sleep
/// assertions, so this is not one of the `SleepBlockMode` switches.
///
/// While the switch is on, the setting follows the power adapter. On battery it pauses and
/// normal sleep returns; if the lid is already closed, the Mac sleeps right away. With
/// "Keep Running on Battery" it pauses only at 10% battery. Software that clears the
/// setting, such as remote desktop or cleaner apps, is undone.
///
/// The change needs root. The first switch asks for an administrator password.
/// "No Password Next Time" installs a sudoers rule that allows only the two
/// `pmset disablesleep` commands. Pausing, resuming, undoing outside changes, and turning
/// the switch on at the next launch happen with nobody at the keyboard, so they rely on
/// that rule. Without it the switch only runs on power: launch on battery leaves it off,
/// unplugging asks once to turn it off, and an outside change turns it off.
///
/// The switch starts on until the user turns it off. That choice is remembered. Quitting
/// puts the setting back without forgetting it, so the next launch turns it on again.
/// A crash that leaves the setting on is kept when the switch is still set to start on.
@MainActor
@Observable
final class LidCloseController {
    enum PauseReason: Equatable {
        case onBattery
        case lowBattery
    }

    static let shared = LidCloseController()

    /// The switch. While it is on, `pauseReason` can still hold the setting off.
    private(set) var isEnabled = false
    private(set) var pauseReason: PauseReason?
    private(set) var isBusy = false
    private(set) var passwordlessEnabled = false
    private(set) var lastError: String?
    /// Something the app changed on its own, such as turning the switch off after unplugging.
    private(set) var notice: String?
    /// How many times this session other software turned the setting off and it was put back.
    private(set) var restoreCount = 0

    /// The setting is on right now because of this switch.
    var isHoldingAwake: Bool {
        isEnabled && preferences.didSetDisableSleep
    }

    /// Needs the password-free rule: the 10% cutoff can come with the lid closed and nobody there to approve it.
    var keepsRunningOnBattery: Bool {
        passwordlessEnabled && preferences.lidKeepOnBattery
    }

    /// True when this app still owes the system a return to normal sleep.
    var needsRestoreOnQuit: Bool {
        isEnabled || preferences.didSetDisableSleep
    }

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let log = AppInfo.logger("LidClose")
    @ObservationIgnored private let screen = LidScreen()
    /// Covers idle sleep in the gap between another program clearing `SleepDisabled` and this app setting it again.
    @ObservationIgnored private let assertion = PowerAssertionManager(
        type: "PreventSystemSleep",
        reason: "\(AppInfo.displayName) - closed lid"
    )
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var isWatchingSystem = false
    @ObservationIgnored private var settingsToken: Int32 = 0
    @ObservationIgnored private var checkTimer: Timer?
    @ObservationIgnored private var lidTimer: Timer?
    @ObservationIgnored private var syncQueued = false
    @ObservationIgnored private var lowBattery = false
    @ObservationIgnored private var declinedPause = false
    @ObservationIgnored private var ownChangeAt = Date.distantPast
    @ObservationIgnored private var restoreBurst = (start: Date.distantPast, count: 0)

    init(preferences: Preferences) {
        self.preferences = preferences
        passwordlessEnabled = preferences.passwordlessInstalled
    }

    private convenience init() {
        self.init(preferences: .shared)
    }

    func setEnabled(_ enabled: Bool, remembering: Bool = true) async -> Bool {
        await perform {
            self.isBusy = true
            defer { self.isBusy = false }
            self.lastError = nil
            self.notice = nil
            let done = enabled ? await self.turnOn() : await self.turnOff()
            if done, remembering {
                self.preferences.lidEnabled = enabled
            }
            self.updateHolding()
            return done
        }
    }

    /// Turns the setting off during quit. Waits out a change already in progress,
    /// then restores sleep only if that change left it disabled. Quitting does not
    /// change whether the next launch turns the switch on.
    func turnOffForQuit() async -> Bool {
        await perform {}
        guard needsRestoreOnQuit else { return true }
        return await setEnabled(false, remembering: false)
    }

    func setKeepOnBattery(_ enabled: Bool) {
        preferences.lidKeepOnBattery = enabled
        scheduleSync()
    }

    func setPasswordless(_ enabled: Bool) async {
        await perform {
            self.isBusy = true
            defer { self.isBusy = false }
            self.lastError = nil
            self.notice = nil
            if enabled {
                let user = NSUserName()
                guard LidCloseCommands.isSafeSudoersUser(user) else {
                    self.lastError = String(localized: "Could not allow switching without a password.")
                    return
                }
                guard await LidCloseCommands.installSudoers(user: user) else {
                    self.lastError = String(localized: "Could not allow switching without a password.")
                    return
                }
                // Prove the rule with the value already in effect, so the check does not change it.
                guard let current = await LidCloseCommands.currentSleepDisabled(),
                      await LidCloseCommands.apply(enabled: current, passwordless: true, allowAdminPrompt: false) == .applied
                else {
                    _ = await LidCloseCommands.removeSudoers()
                    self.lastError = String(localized: "Could not allow switching without a password.")
                    return
                }
                self.preferences.passwordlessInstalled = true
                self.passwordlessEnabled = true
                self.log.info("Password-free closed-lid switch installed")
            } else {
                // Without the rule nothing can pause or resume unattended. On battery the switch goes off first, while sudo still needs no password.
                if self.isEnabled, !LidSystem.onACPower() {
                    guard await self.turnOff() else { return }
                    self.notice = String(localized: "On battery, so closed-lid mode was turned off.")
                }
                guard await LidCloseCommands.removeSudoers() else {
                    self.lastError = String(localized: "Could not remove password-free switching.")
                    return
                }
                self.preferences.passwordlessInstalled = false
                self.passwordlessEnabled = false
                self.log.info("Password-free closed-lid switch removed")
            }
            self.updateHolding()
        }
        scheduleSync()
    }

    /// Turns closed-lid mode on when that is still the saved choice. The choice defaults to on.
    /// A previous run that already left `SleepDisabled` on is kept. If the user turned the
    /// switch off and a crash left the setting on, sleep is restored.
    func enableOnLaunch() async {
        await perform {
            if self.preferences.passwordlessInstalled, !LidCloseCommands.sudoersFileExists {
                self.preferences.passwordlessInstalled = false
                self.passwordlessEnabled = false
            }
            if LidSystem.flag(.lidClosed) != true {
                self.screen.restore()
            }
            guard self.preferences.lidEnabled else {
                guard self.preferences.didSetDisableSleep else { return }
                self.log.info("Closed-lid mode was left on, and it is set to stay off; restoring sleep")
                switch await LidCloseCommands.apply(enabled: false, passwordless: self.preferences.passwordlessInstalled) {
                case .applied:
                    self.preferences.didSetDisableSleep = false
                    self.isEnabled = false
                case .didNotHold, .canceled, .failed:
                    self.isEnabled = true
                    self.lastError = String(localized: "Could not turn off closed-lid mode. Approval was canceled, or macOS did not accept it.")
                    self.watchSystem()
                }
                self.updateHolding()
                return
            }
            if self.preferences.didSetDisableSleep, LidSystem.flag(.sleepDisabled) == true {
                self.isEnabled = true
                self.watchSystem()
                self.refreshPauseReason()
                if self.pauseReason != nil {
                    await self.sync()
                }
                self.updateHolding()
                self.log.info("Closed-lid mode starts on")
                return
            }
            self.isBusy = true
            defer { self.isBusy = false }
            self.lastError = nil
            self.notice = nil
            _ = await self.turnOn()
            self.updateHolding()
        }
    }

    /// For SIGTERM, when there is no time for the usual quit. Only the password-free path runs without a prompt.
    func restoreBeforeExit() {
        screen.restore()
        guard preferences.didSetDisableSleep, passwordlessEnabled else { return }
        let result = runCommand("/usr/bin/sudo", arguments: ["-n", "/usr/bin/pmset", "-a", "disablesleep", "0"], timeout: 5)
        if result.status == 0 {
            preferences.didSetDisableSleep = false
        }
    }

    func dismissError() {
        lastError = nil
        notice = nil
    }

    // MARK: - Switching

    private func turnOn() async -> Bool {
        watchSystem()
        declinedPause = false
        refreshPauseReason()
        if pauseReason != nil {
            // Nothing to change yet. Plugging in turns it on, which needs the password-free rule.
            guard passwordlessEnabled else {
                notice = String(localized: "On battery. Plug in the power adapter, then turn this on.")
                return false
            }
            isEnabled = true
            log.info("Closed-lid mode on, paused until the power adapter is connected")
            return true
        }
        switch await LidCloseCommands.apply(enabled: true, passwordless: passwordlessEnabled) {
        case .applied:
            markApplied(true)
            isEnabled = true
            log.info("Closed-lid mode on")
            return true
        case .didNotHold, .canceled, .failed:
            lastError = String(localized: "Could not turn on closed-lid mode. Approval was canceled, or macOS did not accept it.")
            log.error("Closed-lid mode could not be turned on")
            return false
        }
    }

    private func turnOff() async -> Bool {
        if preferences.didSetDisableSleep || LidSystem.flag(.sleepDisabled) == true {
            switch await LidCloseCommands.apply(enabled: false, passwordless: passwordlessEnabled) {
            case .applied:
                markApplied(false)
            case .didNotHold, .canceled, .failed:
                lastError = String(localized: "Could not turn off closed-lid mode. Approval was canceled, or macOS did not accept it.")
                log.error("Closed-lid mode could not be turned off")
                return false
            }
        }
        isEnabled = false
        pauseReason = nil
        log.info("Closed-lid mode off")
        return true
    }

    private func markApplied(_ applied: Bool) {
        preferences.didSetDisableSleep = applied
        ownChangeAt = Date()
    }

    // MARK: - Following power and outside changes

    private func scheduleSync() {
        guard isEnabled, !syncQueued else { return }
        syncQueued = true
        Task {
            await perform {
                self.syncQueued = false
                await self.sync()
                self.updateHolding()
            }
        }
    }

    /// Brings `SleepDisabled` in line with the switch, the power adapter, and the battery.
    private func sync() async {
        guard isEnabled, let actual = LidSystem.flag(.sleepDisabled) else { return }
        refreshPauseReason()
        if pauseReason == nil {
            if actual {
                if !preferences.didSetDisableSleep { markApplied(true) }
            } else {
                await resume()
            }
        } else if actual, preferences.didSetDisableSleep {
            await pause()
        }
    }

    private func refreshPauseReason() {
        let reason: PauseReason?
        if LidSystem.onACPower() {
            lowBattery = false
            declinedPause = false
            reason = nil
        } else if !keepsRunningOnBattery {
            reason = .onBattery
        } else {
            // Pause at 10% and resume at 15%, so it does not flip back and forth around one value.
            if let percent = LidSystem.batteryPercent() {
                if percent <= 10 {
                    lowBattery = true
                } else if percent >= 15 {
                    lowBattery = false
                }
            }
            reason = lowBattery ? .lowBattery : nil
        }
        if pauseReason != reason {
            pauseReason = reason
        }
    }

    private func resume() async {
        let wasCleared = preferences.didSetDisableSleep
        // This app's own change may not have reached the registry yet.
        if wasCleared, Date().timeIntervalSince(ownChangeAt) <= 3 { return }
        guard allowRestore() else { return }
        switch await LidCloseCommands.apply(enabled: true, passwordless: passwordlessEnabled, allowAdminPrompt: false) {
        case .applied:
            markApplied(true)
            if wasCleared {
                restoreCount += 1
                // Some Macs get it cleared every few minutes. Log the first few and then every 50th.
                if restoreCount <= 3 || restoreCount % 50 == 0 {
                    log.info("Other software cleared SleepDisabled; set it again (#\(self.restoreCount, privacy: .public))")
                }
            } else {
                log.info("Power adapter connected; closed-lid mode resumed")
            }
        case .didNotHold:
            // Another program set it straight back. The next check tries again, within the restore limit.
            ownChangeAt = Date()
            log.debug("SleepDisabled was changed back right after it was set; trying again later")
        case .canceled, .failed:
            // Nobody may be at the keyboard, so there is no prompt. The switch shows what is really in effect.
            markApplied(false)
            isEnabled = false
            pauseReason = nil
            notice = wasCleared
                ? String(localized: "Other software turned closed-lid mode off. With No Password Next Time on, it is put back automatically.")
                : String(localized: "Could not resume closed-lid mode without a password. Turn it on again.")
            log.error("Closed-lid mode could not be set again without a password")
        }
    }

    /// At most 5 restores every 10 seconds, so two tools that each undo the other's change do not loop forever.
    private func allowRestore() -> Bool {
        let now = Date()
        if now.timeIntervalSince(restoreBurst.start) > 10 {
            restoreBurst = (now, 0)
        }
        restoreBurst.count += 1
        return restoreBurst.count <= 5
    }

    private func pause() async {
        // Asked once per unplug. Asking again every few seconds would bury the screen in prompts.
        guard !declinedPause else { return }
        if !passwordlessEnabled { isBusy = true }
        defer { isBusy = false }
        switch await LidCloseCommands.apply(enabled: false, passwordless: passwordlessEnabled) {
        case .applied:
            markApplied(false)
            log.info("Closed-lid mode paused lowBattery=\(self.pauseReason == .lowBattery, privacy: .public)")
            if !passwordlessEnabled {
                // Without the password-free rule nothing could resume it later.
                isEnabled = false
                pauseReason = nil
                notice = String(localized: "Unplugged, so closed-lid mode was turned off.")
            }
            sleepIfLidClosed()
        case .didNotHold, .canceled, .failed:
            declinedPause = true
            lastError = String(localized: "Could not allow sleep on battery. The Mac still stays awake with the lid closed.")
            log.error("Closed-lid mode could not be paused")
        }
    }

    /// Clearing `SleepDisabled` does not put a Mac whose lid is already closed to sleep. `AppleClamshellCausesSleep`
    /// is off while an external display is attached, and that Mac is left awake.
    private func sleepIfLidClosed() {
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard !isHoldingAwake,
                  LidSystem.flag(.sleepDisabled) == false,
                  LidSystem.flag(.lidClosed) == true,
                  LidSystem.flag(.lidClosedCausesSleep) == true
            else { return }
            log.info("Lid closed and sleep allowed; sleeping now")
            let result = await Task.detached {
                runCommand("/usr/bin/pmset", arguments: ["sleepnow"], timeout: 10)
            }.value
            if result.status != 0 {
                log.error("pmset sleepnow failed status=\(result.status, privacy: .public)")
            }
        }
    }

    // MARK: - Watching

    private func watchSystem() {
        guard !isWatchingSystem else { return }
        isWatchingSystem = true

        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let controller = Unmanaged<LidCloseController>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { controller.scheduleSync() }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        } else {
            log.error("Could not watch power source changes")
        }

        // Rewriting power settings can clear SleepDisabled. The notice comes before the new value lands, so look a few times.
        notify_register_dispatch("com.apple.system.powermanagement.prefschange", &settingsToken, .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.powerSettingsChanged() }
        }
    }

    private func powerSettingsChanged() {
        Task {
            var waited = 0.0
            for delay in [0, 0.2, 1, 2.5] {
                try? await Task.sleep(for: .seconds(delay - waited))
                waited = delay
                scheduleSync()
            }
        }
    }

    /// Starts or stops what runs alongside the setting: the backup assertion, the periodic check, and the backlight.
    private func updateHolding() {
        if isHoldingAwake {
            assertion.activate()
        } else {
            assertion.release()
        }

        if isEnabled {
            if checkTimer == nil {
                // Catches a missed notice, such as unplugging while asleep. Reading one registry value is cheap.
                checkTimer = repeatingTimer(every: 5) { $0.scheduleSync() }
            }
        } else {
            checkTimer?.invalidate()
            checkTimer = nil
        }

        if isHoldingAwake {
            if lidTimer == nil {
                lidTimer = repeatingTimer(every: 1) { controller in
                    controller.screen.tick(lidClosed: LidSystem.flag(.lidClosed) == true)
                }
            }
        } else {
            lidTimer?.invalidate()
            lidTimer = nil
            screen.restore()
        }
    }

    private func repeatingTimer(
        every seconds: TimeInterval,
        _ action: @escaping @MainActor @Sendable (LidCloseController) -> Void
    ) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        }
        timer.tolerance = seconds / 5
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func perform<T: Sendable>(_ body: @escaping @MainActor () async -> T) async -> T {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            return await body()
        }
        tail = Task { _ = await task.value }
        return await task.value
    }
}

/// Power and lid state, read straight from the power manager. Cheap enough to read every second.
private enum LidSystem {
    enum Flag: String {
        case sleepDisabled = "SleepDisabled"
        case lidClosed = "AppleClamshellState"
        /// Off while an external display keeps a closed Mac awake.
        case lidClosedCausesSleep = "AppleClamshellCausesSleep"
    }

    /// `nil` when the power manager cannot be read. A missing key reads as `false`.
    static func flag(_ flag: Flag) -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        let value = IORegistryEntryCreateCFProperty(root, flag.rawValue as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        return (value as? Bool) ?? false
    }

    static func onACPower() -> Bool {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let type = IOPSGetProvidingPowerSourceType(info).takeUnretainedValue() as String
        return type == kIOPSACPowerValue
    }

    static func batteryPercent() -> Int? {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let percent = description[kIOPSCurrentCapacityKey] as? Int
            else { continue }
            return percent
        }
        return nil
    }
}

private enum LidCloseCommands {
    static let sudoersPath = "/etc/sudoers.d/awakekeeperlite"

    enum ApplyResult: Equatable {
        case applied
        /// The password-free command ran, but something changed the value straight back.
        case didNotHold
        case canceled
        case failed
    }

    static var sudoersFileExists: Bool {
        FileManager.default.fileExists(atPath: sudoersPath)
    }

    static func isSafeSudoersUser(_ user: String) -> Bool {
        !user.isEmpty && user.unicodeScalars.allSatisfy { scalar in
            CharacterSet.sudoersUser.contains(scalar)
        }
    }

    static func sudoersLine(user: String) -> String {
        "\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0"
    }

    /// `SleepDisabled` in `pmset -g` output. A missing key means the setting is off.
    static func sleepDisabledValue(in output: String) -> Bool {
        for raw in output.split(whereSeparator: \.isNewline) {
            let parts = raw.split(whereSeparator: \.isWhitespace)
            guard let key = parts.first, key.caseInsensitiveCompare("SleepDisabled") == .orderedSame else { continue }
            return parts.count >= 2 && parts[1] == "1"
        }
        return false
    }

    /// `nil` when `pmset -g` cannot be read.
    static func currentSleepDisabled() async -> Bool? {
        guard let output = await pmsetSettings() else { return nil }
        return sleepDisabledValue(in: output)
    }

    static func apply(enabled: Bool, passwordless: Bool, allowAdminPrompt: Bool = true) async -> ApplyResult {
        let value = enabled ? "1" : "0"
        if passwordless {
            let sudo = await run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", value])
            if sudo.status == 0 {
                return await currentMatches(enabled) ? .applied : .didNotHold
            }
            if !allowAdminPrompt { return .failed }
        } else if !allowAdminPrompt {
            return .failed
        }
        let admin = await runAdmin("/usr/bin/pmset -a disablesleep \(value)")
        if admin.canceled { return .canceled }
        return await currentMatches(enabled) ? .applied : .failed
    }

    static func installSudoers(user: String) async -> Bool {
        let path = "/tmp/awakekeeperlite-\(UUID().uuidString).sudoers"
        let body = """
        # Installed by AwakeKeeper Lite. Allows only the closed-lid sleep switch.
        \(sudoersLine(user: user))

        """
        do {
            try Data(body.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            return false
        }
        defer { try? FileManager.default.removeItem(atPath: path) }

        let command = """
        /usr/sbin/visudo -cf \(path) && \
        /usr/sbin/chown root:wheel \(path) && \
        /bin/chmod 0440 \(path) && \
        /bin/mv -f \(path) \(sudoersPath) && \
        { /usr/sbin/visudo -c || { /bin/rm -f \(sudoersPath); exit 1; }; }
        """
        let result = await runAdmin(command)
        return result.status == 0 && !result.canceled && sudoersFileExists
    }

    static func removeSudoers() async -> Bool {
        let result = await runAdmin("/bin/rm -f \(sudoersPath)")
        return result.status == 0 && !result.canceled && !sudoersFileExists
    }

    private static func currentMatches(_ enabled: Bool) async -> Bool {
        guard let output = await pmsetSettings() else { return false }
        return sleepDisabledValue(in: output) == enabled
    }

    private static func pmsetSettings() async -> String? {
        let result = await run("/usr/bin/pmset", ["-g"])
        guard result.status == 0 else { return nil }
        return String(data: result.stdout, encoding: .utf8)
    }

    private static func run(_ executable: String, _ arguments: [String]) async -> CommandResult {
        await Task.detached {
            runCommand(executable, arguments: arguments, timeout: 20)
        }.value
    }

    private static func runAdmin(_ command: String) async -> CommandResult {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        return await Task.detached {
            runCommand("/usr/bin/osascript", arguments: ["-e", script], timeout: 600)
        }.value
    }
}

private extension CommandResult {
    var canceled: Bool {
        let text = (String(data: stderr, encoding: .utf8) ?? "") + (String(data: stdout, encoding: .utf8) ?? "")
        return text.contains("-128")
            || text.localizedCaseInsensitiveContains("canceled")
            || text.contains("取消")
    }
}

private extension CharacterSet {
    static let sudoersUser = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
}
