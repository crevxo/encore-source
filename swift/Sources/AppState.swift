import AppKit
import Combine
import IOKit.hid
import SwiftUI

struct MacroInfo: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let url: URL
    let count: Int
}

enum StatusKind { case idle, running, recording, binding }

enum PermissionNotice: Identifiable {
    case accessibility
    case inputMonitoring

    var id: String {
        switch self {
        case .accessibility: return "accessibility"
        case .inputMonitoring: return "input-monitoring"
        }
    }

    var title: String {
        switch self {
        case .accessibility: return "Accessibility is needed"
        case .inputMonitoring: return "Input Monitoring is needed"
        }
    }

    var message: String {
        switch self {
        case .accessibility:
            return "Allow Encore to send keystrokes and clicks, then try again."
        case .inputMonitoring:
            return "Allow Encore to hear your keyboard and mouse input so it can record a macro."
        }
    }

    var settingsAnchor: String {
        switch self {
        case .accessibility: return "Privacy_Accessibility"
        case .inputMonitoring: return "Privacy_ListenEvent"
        }
    }
}

/// Encore cannot do anything useful without both of these, so it does
/// nothing at all until it has them.
struct Permissions: Equatable {
    var accessibility = false
    var inputMonitoring = false

    /// Everything stays switched off until both are granted.
    var ready: Bool { accessibility && inputMonitoring }

    /// Input Monitoring only. IOHIDCheckAccess never raises a dialog, so
    /// this is safe to call as often as we like.
    static func inputMonitoringGranted() -> Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    /// This is a silent status check. It never requests permission; the
    /// explicit Allow button is still the only thing that can do that.
    /// Reading it repeatedly means the gate opens as soon as System
    /// Settings records a grant, even while Encore remains in front.
    static func accessibilityGranted() -> Bool {
        AXIsProcessTrusted()
    }

    static func current() -> Permissions {
        // A debug switch so the locked-out state can be inspected on a
        // machine where permission is already granted.
        if CommandLine.arguments.contains("--pretend-no-permission") {
            return Permissions()
        }
        return Permissions(accessibility: accessibilityGranted(),
                           inputMonitoring: inputMonitoringGranted())
    }
}

enum Mode: String, CaseIterable, Identifiable {
    case repeatKey = "Repeat"
    case macro = "Macro"
    var id: String { rawValue }
}

/// Something destructive just happened and can still be taken back.
struct UndoOffer: Identifiable {
    let id = UUID()
    let message: String
    let restore: () -> Void
    var expires: TimeInterval
}

@MainActor
final class AppState: ObservableObject {
    @Published var settings: Settings { didSet { scheduleSave() } }
    @Published private(set) var isRepeating = false
    @Published private(set) var isRecording = false
    @Published private(set) var isPlaying = false
    @Published private(set) var eventCount = 0
    @Published private(set) var logTail = ""
    @Published private(set) var macros: [MacroInfo] = []
    @Published private(set) var statusText = "Ready"
    @Published private(set) var statusKind: StatusKind = .idle
    @Published var mode: Mode = .repeatKey
    /// What the engine is doing right now, read every tick while active.
    @Published private(set) var firedCount = 0
    @Published private(set) var nextFireIn: Double = 0
    @Published private(set) var stepIndex = 0
    @Published private(set) var stepCount = 0
    @Published private(set) var loopIndex = 0
    @Published private(set) var loopTotal = 0
    @Published private(set) var macroDuration: Double = 0
    @Published private(set) var undoOffer: UndoOffer?
    /// True while macOS is refusing synthetic keystrokes.
    @Published private(set) var keyboardBlocked = false
    @Published private(set) var permissions = Permissions()
    @Published var permissionNotice: PermissionNotice?
    @Published var confirmFastAutoclick = false
    /// Agreeing once covers the whole session — the warning is about
    /// understanding the risk, and you only need to understand it once.
    /// Deliberately not persisted: a new launch is a fair time to re-warn.
    private var fastRateAcknowledged = false
    /// What the interval was before it went fast, so declining can put it
    /// back rather than leaving a value the user just refused.
    private var intervalBeforeFast: Double = AppState.fastThreshold

    /// Clicks quicker than this are worth a word of warning.
    static let fastThreshold: Double = 100
    @Published private(set) var failsafeTriggered = false
    /// Non-nil while the user is picking a new key for that action.
    @Published var binding: Action?

    private let repeater = Repeater()
    private let recorder = Recorder()
    private let player = Player()

    private var monitors: [Any] = []
    private var globalHotkeysInstalled = false
    private var localHotkeysInstalled = false
    private var saveWork: DispatchWorkItem?
    private var ticker: Timer?
    private var graceUntil: TimeInterval = 0
    private var lastState: [Bool] = []
    private var idleTicks = 0
    private var iconFrames: [String: [NSImage]] = [:]
    private var iconTimer: Timer?
    private var iconStep = 0
    private var iconStateKey = ""
    private var requestedAccessibility = false
    private var requestedInputMonitoring = false
    private let interactiveLaunch = CommandLine.arguments.count == 1
    private static let iconFrameCount = 20
    private static let iconSize: CGFloat = 224

    init() {
        Paths.ensure()
        permissions = Permissions.current()
        settings = Settings.load()
        reloadMacros()
        installHotkeys()
        refreshStatus()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) {
            [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        if interactiveLaunch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.beginPermissionFlow()
            }
        }
        // macOS brings Encore forward after its own permission prompts and
        // after a trip to System Settings. That is the one useful moment to
        // read the switches again — never in a background polling loop.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.interactiveLaunch else { return }
                self.continuePermissionFlow()
            }
        }
    }

    /// Re-reads both permissions, Accessibility included, and unlocks the
    /// app if they have arrived.
    func recheckPermissions() {
        let live = Permissions.current()
        guard live != permissions else { return }
        permissions = live
        installHotkeys()
        refreshStatus()
    }

    private func beginPermissionFlow() {
        recheckPermissions()
        requestNextMissingPermission()
    }

    private func continuePermissionFlow() {
        recheckPermissions()
        requestNextMissingPermission()
    }

    /// Each native dialog may appear once per launch, never in a loop.
    private func requestNextMissingPermission() {
        guard !permissions.ready else { return }
        if !permissions.accessibility && !requestedAccessibility {
            requestedAccessibility = true
            requestAccessibility()
            return
        }
        if !permissions.inputMonitoring && !requestedInputMonitoring {
            requestedInputMonitoring = true
            requestInputMonitoring()
        }
    }

    // ── saving ──
    private func scheduleSave() {
        saveWork?.cancel()
        let snapshot = settings
        let work = DispatchWorkItem { snapshot.save() }
        saveWork = work
        // Coalesce slider drags into one write.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func saveNow() {
        saveWork?.cancel()
        settings.save()
    }

    // ── transport ──
    func toggleRepeat() {
        guard canUseEncore() else { return }
        if !repeater.running {
            stopOthers(keep: .repeatKey)
            repeater.key = settings.repeatKey.isEmpty ? "e" : settings.repeatKey
            repeater.interval = max(0, settings.interval) / 1000
            repeater.jitter = max(0, settings.jitter) / 1000
            repeater.hold = max(0, settings.hold) / 1000
            repeater.clickMode = settings.clickMode
            repeater.clickButton = settings.clickButton
            repeater.stopOnLag = settings.stopOnLag
            repeater.lagLimit = max(0.25, settings.lagLimit)
        }
        repeater.toggle()
        firedCount = 0
        nextFireIn = 0
        afterTransport()
    }

    func requestRepeatToggle() {
        toggleRepeat()
    }

    /// Called when the interval has been changed. Warns at the moment the
    /// value is set rather than on every Start, so the question arrives
    /// while you're deciding the number, not while you're trying to use it.
    func noteIntervalChanged() {
        guard settings.clickMode, !fastRateAcknowledged,
              !confirmFastAutoclick else {
            if settings.interval >= Self.fastThreshold {
                intervalBeforeFast = settings.interval
            }
            return
        }
        if settings.interval < Self.fastThreshold {
            confirmFastAutoclick = true
        } else {
            intervalBeforeFast = settings.interval
        }
    }

    /// Understood — stop asking for the rest of this session.
    func acknowledgeFastRate() {
        fastRateAcknowledged = true
        confirmFastAutoclick = false
    }

    /// Declined — put the interval back where it was.
    func declineFastRate() {
        confirmFastAutoclick = false
        settings.interval = max(intervalBeforeFast, Self.fastThreshold)
    }

    func toggleRecord() {
        guard canUseEncore() else { return }
        if recorder.recording {
            recorder.stop()
        } else {
            guard settings.captureKeys || settings.captureClicks
                    || settings.captureMoves else {
                alert("Choose something to capture",
                      "Turn on keystrokes, clicks, or movement before recording.")
                return
            }
            stopOthers(keep: .record)
            recorder.start(keys: settings.captureKeys,
                           clicks: settings.captureClicks,
                           moves: settings.captureMoves)
        }
        afterTransport()
    }

    func togglePlay() {
        guard canUseEncore() else { return }
        if player.playing {
            player.stop()
        } else {
            stopOthers(keep: .play)
            player.play(recorder.events, speed: settings.speed,
                        loops: Int(settings.loops) ?? 1)
        }
        afterTransport()
    }

    func stopEverything() {
        stopOthers(keep: nil)
        afterTransport()
    }

    private func canUseEncore() -> Bool {
        guard permissions.ready else {
            permissionNotice = permissions.accessibility
                ? .inputMonitoring : .accessibility
            return false
        }
        return true
    }

    func clearRecording() {
        let saved = recorder.events
        guard !saved.isEmpty else { return }
        recorder.clear()
        eventCount = 0
        macroDuration = 0
        logTail = ""
        offerUndo("Cleared \(saved.count) events") { [weak self] in
            guard let self else { return }
            recorder.replace(saved)
            eventCount = saved.count
            macroDuration = recorder.duration
            refreshStatus()
        }
        refreshStatus()
    }

    private func offerUndo(_ message: String,
                           restore: @escaping () -> Void) {
        undoOffer = UndoOffer(message: message, restore: restore,
                              expires: now() + 12)
    }

    func takeBack() {
        guard let offer = undoOffer else { return }
        offer.restore()
        undoOffer = nil
    }

    /// Only one of repeat / record / play runs at a time.
    private func stopOthers(keep: Action?) {
        if keep != .repeatKey { repeater.stop() }
        if keep != .record { recorder.stop() }
        if keep != .play { player.stop() }
    }

    private func afterTransport() {
        undoOffer = nil
        // Ignore hotkeys briefly so the key that started this can't
        // instantly stop it again.
        graceUntil = now() + 0.4
        syncState()
    }

    // ── macros ──
    func reloadMacros() {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: Paths.macroDir, includingPropertiesForKeys: nil)) ?? []
        macros = urls
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { MacroInfo(name: $0.deletingPathExtension().lastPathComponent,
                             url: $0,
                             count: MacroFile.eventCount($0) ?? 0) }
    }

    func load(_ macro: MacroInfo) {
        guard let events = try? MacroFile.load(macro.url) else {
            alert("Could not open \(macro.name)",
                  "The file may be damaged.")
            return
        }
        recorder.replace(events)
        eventCount = events.count
        macroDuration = recorder.duration
        logTail = ""
        setStatus("Loaded \(macro.name) — \(events.count) events", .running)
    }

    /// Moves the file to the Trash rather than unlinking it, and offers to
    /// put it straight back. Nothing here destroys a macro outright.
    func delete(_ macro: MacroInfo) {
        var trashed: NSURL?
        do {
            try FileManager.default.trashItem(at: macro.url,
                                              resultingItemURL: &trashed)
        } catch {
            alert("Could not delete \(macro.name)", error.localizedDescription)
            return
        }
        reloadMacros()
        let restoreFrom = trashed as URL?
        offerUndo("Moved “\(macro.name)” to the Trash") { [weak self] in
            guard let self, let restoreFrom else { return }
            try? FileManager.default.moveItem(at: restoreFrom, to: macro.url)
            reloadMacros()
        }
    }

    func saveRecording() {
        guard !recorder.events.isEmpty else {
            alert("Nothing to save", "Record something first.")
            return
        }
        let panel = NSSavePanel()
        panel.directoryURL = Paths.macroDir
        panel.nameFieldStringValue = "macro.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? MacroFile.save(recorder.events, to: url)
        reloadMacros()
    }

    private func alert(_ title: String, _ message: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.runModal()
    }

    // ── hotkeys ──
    /// The global monitor is what listens for hotkeys outside Encore, and
    /// macOS raises its own Accessibility prompt the moment an untrusted
    /// app asks for one — unprompted, and it never closes on its own. So
    /// it waits until permission is actually granted. The local monitor
    /// needs no permission and is installed straight away, so binding a
    /// hotkey still works before then.
    private func installHotkeys() {
        if permissions.ready && !globalHotkeysInstalled {
            if let global = NSEvent.addGlobalMonitorForEvents(
                matching: .keyDown, handler: { [weak self] event in
                    Task { @MainActor in
                        _ = self?.fire(CGKeyCode(event.keyCode))
                    }
                }) {
                monitors.append(global)
                globalHotkeysInstalled = true
            }
        }
        guard !localHotkeysInstalled else { return }
        localHotkeysInstalled = true
        let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
            [weak self] event in
            guard let self else { return event }
            if let action = binding {
                finishBinding(action, event: event)
                return nil
            }
            if event.keyCode == 53 {          // esc leaves a text field
                NSApp.keyWindow?.makeFirstResponder(nil)
                return nil
            }
            return fire(CGKeyCode(event.keyCode)) ? nil : event
        }
        if let local { monitors.append(local) }
    }

    @discardableResult
    private func fire(_ code: CGKeyCode) -> Bool {
        guard binding == nil, permissions.ready else { return false }
        guard let action = Action.allCases.first(where: {
            settings.code($0) == Int(code) && settings.code($0) >= 0
        }) else { return false }

        if action != .stopAll {
            if now() < max(graceUntil, player.graceUntil) { return true }
            // While something runs, only its own key and stop work.
            if isRecording && action != .record { return true }
            if isPlaying && action != .play { return true }
            if isRepeating && action != .repeatKey { return true }
        }
        switch action {
        case .repeatKey: requestRepeatToggle()
        case .record: toggleRecord()
        case .play: togglePlay()
        case .stopAll: stopEverything()
        }
        return true
    }

    func beginBinding(_ action: Action) {
        binding = action
        setStatus("Press a key for “\(action.title)” — delete clears, "
                  + "esc cancels", .binding)
    }

    private func finishBinding(_ action: Action, event: NSEvent) {
        binding = nil
        switch event.keyCode {
        case 53: break                                  // esc → cancel
        case 51: settings.unbind(action)                // delete → clear
        default:
            settings.bind(action, code: Int(event.keyCode),
                          label: Keys.label(vk: CGKeyCode(event.keyCode),
                                            characters: event.charactersIgnoringModifiers ?? ""))
        }
        saveNow()
        refreshStatus()
    }

    // ── periodic refresh ──
    private func tick() {
        let state = [repeater.running, recorder.recording, player.playing]
        let busy = state.contains(true)

        if !busy && undoOffer == nil {
            // Nothing is happening: check in a few times a second, not ten.
            idleTicks += 1
            guard idleTicks >= 5 else { return }
        }
        idleTicks = 0

        if state != lastState {
            lastState = state
            syncState()               // also covers playback ending on its own
        }

        if let offer = undoOffer, now() > offer.expires { undoOffer = nil }

        let blocked = Synth.keyboardBlocked
        if blocked != keyboardBlocked { keyboardBlocked = blocked }

        // Live readouts — the whole point of the main panel.
        if repeater.running {
            firedCount = repeater.fired
            nextFireIn = max(0, repeater.nextDue - now())
        }
        if player.playing {
            stepIndex = player.stepIndex
            stepCount = player.stepCount
            loopIndex = player.loopIndex
            loopTotal = player.loopTotal
            refreshStatus()
        }
        if recorder.recording {
            let n = recorder.events.count
            if n != eventCount {
                eventCount = n
                macroDuration = recorder.duration
                logTail = recorder.events.suffix(5).map(\.logLine)
                    .joined(separator: "\n")
                refreshStatus()
            }
        }
    }

    private func syncState() {
        isRepeating = repeater.running
        isRecording = recorder.recording
        isPlaying = player.playing
        lastState = [isRepeating, isRecording, isPlaying]
        if repeater.stoppedForLag {
            failsafeTriggered = true
            setStatus("Stopped — your Mac fell behind", .idle)
        } else if isRepeating {
            failsafeTriggered = false
        }
        if !isRecording {
            eventCount = recorder.events.count
            macroDuration = recorder.duration
        }
        updateDockIcon()
        refreshStatus()
    }

    private func dockState() -> IconArt.State {
        if isRecording { return .recording }
        if isPlaying { return .playing }
        if isRepeating { return .repeating }
        return .idle
    }

    private func dockKey(_ state: IconArt.State) -> String {
        switch state {
        case .idle: return "idle"
        case .repeating: return "repeating"
        case .recording: return "recording"
        case .playing: return "playing"
        }
    }

    /// Frames are drawn once per state and kept, so animating costs a lookup
    /// and an assignment rather than a redraw.
    private func dockFrames(_ state: IconArt.State) -> [NSImage] {
        let key = dockKey(state)
        if let cached = iconFrames[key] { return cached }
        let count = Self.iconFrameCount
        let made = (0..<count).map { step in
            IconArt.image(size: Self.iconSize, state: state,
                          phase: Double(step) / Double(count))
        }
        iconFrames[key] = made
        return made
    }

    /// Still while idle, pulsing while working — and the colour says which
    /// kind of work it is.
    private func updateDockIcon() {
        let state = dockState()
        let key = dockKey(state)
        guard key != iconStateKey else { return }
        iconStateKey = key

        iconTimer?.invalidate()
        iconTimer = nil

        guard state.moving else {
            NSApp.applicationIconImage = dockFrames(.idle).first
            return
        }

        let frames = dockFrames(state)
        iconStep = 0
        NSApp.applicationIconImage = frames[0]
        iconTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 14,
                                         repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.iconStep = (self.iconStep + 1) % frames.count
                NSApp.applicationIconImage = frames[self.iconStep]
            }
        }
    }

    // ── the automatic rules, restated in plain language ──

    /// What playback will do, said where you can see the macro it applies to.
    var playbackRule: String {
        let times = Int(settings.loops) ?? 1
        let repeats = times <= 0
            ? "repeating until you stop it"
            : (times == 1 ? "once" : "\(times) times")
        let speed = settings.speed == 1
            ? ""
            : String(format: " at %.2f× speed", settings.speed)
        return "Plays back \(repeats)\(speed). "
            + "\(settings.label(.play)) starts and stops it."
    }

    var loopTotalText: String {
        loopTotal <= 0
            ? "loop \(loopIndex) · repeating until you stop it"
            : "loop \(loopIndex) of \(loopTotal)"
    }

    /// Only one of repeat / record / play may run. Say so, but only when
    /// something else is actually running and the rule is about to bite.
    var crossModeNote: String? {
        switch mode {
        case .repeatKey:
            if isRecording { return "recording is running — starting this stops it" }
            if isPlaying { return "playback is running — starting this stops it" }
        case .macro:
            if isRepeating { return "repeat is running — starting this stops it" }
        }
        return nil
    }

    // ── permissions ──
    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue()
                       as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        // If it gets granted while Encore is still frontmost, no
        // activation follows to notice it, so look again shortly.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            Task { @MainActor in self?.continuePermissionFlow() }
        }
    }

    func requestInputMonitoring() {
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            Task { @MainActor in self?.continuePermissionFlow() }
        }
    }

    func openPermissionSettings(_ notice: PermissionNotice) {
        let base = "x-apple.systempreferences:com.apple.preference.security?"
        if let url = URL(string: base + notice.settingsAnchor) {
            NSWorkspace.shared.open(url)
        }
    }

    // ── status line ──
    private func setStatus(_ text: String, _ kind: StatusKind) {
        statusText = text
        statusKind = kind
    }

    func refreshStatus() {
        if binding != nil { return }
        if failsafeTriggered {
            setStatus("Stopped — your Mac fell behind", .idle)
            return
        }
        guard permissions.ready else {
            setStatus("Waiting for permission — nothing will run until both "
                      + "are allowed", .binding)
            return
        }
        if isRepeating {
            let what = settings.clickMode
                ? "clicking \(settings.clickButton)"
                : "pressing \(settings.repeatKey)"
            setStatus("Repeating — \(what) every \(Int(settings.interval)) ms",
                      .running)
        } else if isRecording {
            setStatus("Recording — \(eventCount) events · "
                      + "\(settings.label(.record)) to stop", .recording)
        } else if isPlaying {
            let where_ = player.loopTotal <= 0
                ? "loop \(player.loopIndex)"
                : "loop \(player.loopIndex) of \(player.loopTotal)"
            setStatus("Playing — \(where_)", .running)
        } else {
            setStatus("Ready — \(eventCount) events loaded · "
                      + "\(settings.label(.stopAll)) stops everything", .idle)
        }
    }
}
