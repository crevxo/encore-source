import SwiftUI

// ─── the whole type scale: two sizes, everything else is weight and colour ──
private let bodyFont = Font.system(size: 13)
private let bodyStrong = Font.system(size: 13, weight: .semibold)
private let smallFont = Font.system(size: 11)
private let counterFont = Font.system(size: 13, weight: .bold).monospacedDigit()
private let logFont = Font.system(size: 11, design: .monospaced)
private let labelColumn: CGFloat = 78

// ─── plain-language descriptions of what the settings will do ─────
func spellOut(milliseconds ms: Double) -> String {
    if ms >= 60_000 {
        let minutes = ms / 60_000
        if minutes == minutes.rounded() {
            return "\(Int(minutes)) minute" + (minutes == 1 ? "" : "s")
        }
        return String(format: "%.1f minutes", minutes)
    }
    if ms >= 1000 {
        let seconds = ms / 1000
        if seconds == seconds.rounded() {
            return "\(Int(seconds)) second" + (seconds == 1 ? "" : "s")
        }
        return String(format: "%.1f seconds", seconds)
    }
    return "\(Int(ms)) milliseconds"
}

func spellOut(seconds: Double) -> String {
    seconds < 1 ? String(format: "%.1f seconds", seconds)
                : String(format: "%.0f seconds", seconds)
}

/// How a key should read on screen: "e", "Space", "F1".
func keyName(_ token: String) -> String {
    let resolved = Synth.resolve(token)
    if let vk = resolved.vk, let label = Keys.vkToLabel[vk] { return label }
    if let literal = resolved.literal { return literal }
    return token
}

// ─── stage: what is happening, right now ──────────────────────────

/// A line of the stage. Headline carries weight, detail carries colour.
struct StageLine: View {
    let headline: String
    var detail: String?
    var caution = false

    private var headlineColor: Color { caution ? .red : .primary }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(headline)
                .font(bodyStrong)
                .foregroundStyle(headlineColor)
            if let detail {
                Text(detail)
                    .font(smallFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct Stage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 8,
                                             style: .continuous))
    }
}

/// The live count of events actually sent — the app showing its work.
struct LiveCounter: View {
    let count: Int
    let noun: String

    var body: some View {
        HStack(spacing: 5) {
            Text("\(count)")
                .font(counterFont)
                .foregroundStyle(Color.accentColor)
                .contentTransition(.numericText())
            Text(noun)
                .font(bodyFont)
                .foregroundStyle(.secondary)
        }
    }
}

struct RepeatStage: View {
    @ObservedObject var state: AppState

    private var target: String {
        state.settings.clickMode
            ? "\(state.settings.clickButton) click"
            : "the \(keyName(state.settings.repeatKey)) key"
    }

    private var rule: String {
        var line = "Sends \(target) every "
            + spellOut(milliseconds: state.settings.interval)
        if state.settings.jitter > 0 {
            line += ", give or take "
                + spellOut(milliseconds: state.settings.jitter)
        }
        if state.settings.hold > 0 {
            line += ", holding it down for "
                + spellOut(milliseconds: state.settings.hold)
        }
        return line + "."
    }

    private var cautionDetail: String {
        let stop = state.settings.label(.stopAll)
        return "That is faster than most apps can keep up with — your Mac "
            + "may be hard to use while it runs. \(stop) stops everything."
    }

    private var calmDetail: String {
        let stop = state.settings.label(.stopAll)
        let wait = spellOut(milliseconds: state.settings.interval)
        return "Starts \(wait) after you press Start, then keeps going "
            + "until you stop it. \(stop) stops everything."
    }

    private var blockedWarning: String {
        "macOS is blocking synthetic keystrokes right now — the screen is "
        + "locked, or a password field has focus. Clicks still work."
    }

    private var tooFast: Bool {
        state.settings.interval < 25 && state.settings.jitter == 0
    }

    var body: some View {
        Stage {
            if state.isRepeating {
                VStack(alignment: .leading, spacing: 8) {
                    LiveCounter(count: state.firedCount, noun: "sent so far")
                    if state.settings.interval >= 200 {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                        Text("next one in "
                             + String(format: "%.1fs", state.nextFireIn))
                            .font(smallFont)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(rule)
                            .font(smallFont)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if state.keyboardBlocked && !state.settings.clickMode {
                StageLine(headline: "Keystrokes are blocked",
                          detail: blockedWarning, caution: true)
            } else {
                StageLine(
                    headline: rule,
                    detail: tooFast
                        ? cautionDetail : calmDetail,
                    caution: tooFast)
            }
        }
    }

    private var progress: Double {
        let total: Double = state.settings.interval + state.settings.hold
        let span: Double = max(1.0, total) / 1000.0
        let done: Double = 1.0 - (state.nextFireIn / span)
        return min(1.0, max(0.0, done))
    }
}

struct MacroStage: View {
    @ObservedObject var state: AppState

    private var recordingHint: String {
        let key = state.settings.label(.record)
        return "Go do the thing you want repeated. \(key) stops recording."
    }

    private var emptyHint: String {
        let key = state.settings.label(.record)
        return "Press \(key) anywhere to start recording. Every key and "
            + "click is captured until you press it again."
    }

    private var playProgress: Double {
        guard state.stepCount > 0 else { return 0 }
        let done = Double(state.stepIndex)
        let total = Double(state.stepCount)
        return done / total
    }

    private var loadedHeadline: String {
        let length = spellOut(seconds: state.macroDuration)
        return "\(state.eventCount) events · \(length)"
    }

    var body: some View {
        Stage {
            if state.isRecording {
                VStack(alignment: .leading, spacing: 6) {
                    LiveCounter(count: state.eventCount, noun: "captured")
                    Text(state.logTail.isEmpty ? recordingHint
                         : state.logTail)
                        .font(state.logTail.isEmpty ? smallFont : logFont)
                        .textSelection(.disabled)
                        .foregroundStyle(.secondary)
                        .lineLimit(5)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            } else if state.isPlaying {
                VStack(alignment: .leading, spacing: 8) {
                    LiveCounter(count: state.stepIndex,
                                noun: "of \(state.stepCount) steps")
                    ProgressView(value: playProgress)
                        .progressViewStyle(.linear)
                    Text(state.loopTotalText)
                        .font(smallFont)
                        .foregroundStyle(.secondary)
                }
            } else if state.eventCount == 0 {
                // The empty state is the first thing anyone sees here.
                StageLine(
                    headline: "No macro yet",
                    detail: emptyHint)
            } else {
                StageLine(
                    headline: loadedHeadline,
                    detail: state.playbackRule)
            }
        }
    }
}

// ─── controls ─────────────────────────────────────────────────────
struct SettingRow<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(bodyFont)
                .foregroundStyle(.secondary)
                .frame(width: labelColumn, alignment: .leading)
            content
            Spacer(minLength: 0)
        }
    }
}

struct NumberField: View {
    @Binding var value: Double
    var decimals = 0
    var width: CGFloat = 64

    var body: some View {
        TextField("", value: $value,
                  format: .number.grouping(.never)
                      .precision(.fractionLength(decimals)))
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .font(bodyFont)
            .frame(width: width)
    }
}

struct KeyBadge: View {
    @ObservedObject var state: AppState
    let action: Action
    var width: CGFloat = 46

    var body: some View {
        let binding = state.binding == action
        Button(binding ? "press…" : state.settings.label(action)) {
            state.beginBinding(action)
        }
        .font(smallFont)
        .frame(width: width)
        .tint(binding ? Color.red : nil)
        .help("Hotkey — click, then press any key")
    }
}

struct RepeatControls: View {
    @ObservedObject var state: AppState
    @State private var showAdvanced = false

    /// The stored value stays in milliseconds — that's the on-disk format
    /// in settings.json, and what the engine already expects — but seconds
    /// is what a person actually wants to type or read.
    private var intervalSeconds: Binding<Double> {
        Binding(
            get: { state.settings.interval / 1000 },
            set: { state.settings.interval = max(0, $0) * 1000 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingRow(label: "Send") {
                Picker("", selection: $state.settings.clickMode) {
                    Text("Key").tag(false)
                    Text("Click").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 118)

                if state.settings.clickMode {
                    Picker("", selection: $state.settings.clickButton) {
                        Text("Left").tag("left")
                        Text("Right").tag("right")
                        Text("Middle").tag("middle")
                    }
                    .labelsHidden()
                    .frame(width: 96)
                } else {
                    TextField("", text: $state.settings.repeatKey)
                        .textFieldStyle(.roundedBorder)
                        .font(bodyFont)
                        .frame(width: 56)
                    Text("e · <space> · <f1>")
                        .font(smallFont)
                        .foregroundStyle(.tertiary)
                }
            }

            SettingRow(label: "Every") {
                // The slider is for quick, rough adjustment; the number
                // box beside it is what actually has no cap and no
                // minimum step — 0.05 and 300 are both just as typeable
                // regardless of where the slider's range ends.
                Slider(value: intervalSeconds, in: 0...60)
                // 3 decimals keeps the same 1ms resolution the old
                // millisecond field had — 0.001s reads clean, not 0.0009999.
                NumberField(value: intervalSeconds, decimals: 3, width: 84)
                Text("seconds")
                    .font(bodyFont)
                    .foregroundStyle(.secondary)
            }

            DisclosureGroup(isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 10) {
                    SettingRow(label: "Vary by") {
                        Slider(value: $state.settings.jitter, in: 0...500)
                        NumberField(value: $state.settings.jitter)
                        Text("± milliseconds")
                            .font(bodyFont)
                            .foregroundStyle(.secondary)
                    }
                    SettingRow(label: "Hold for") {
                        Slider(value: $state.settings.hold, in: 0...1000)
                        NumberField(value: $state.settings.hold)
                        Text("milliseconds")
                            .font(bodyFont)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 8)
            } label: {
                Text("Timing detail")
                    .font(smallFont)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// One saved macro. Delete only shows up when you point at the row.
struct MacroRow: View {
    @ObservedObject var state: AppState
    let macro: MacroInfo
    let isSelected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Text(macro.name)
                .font(bodyFont)
            Spacer()
            if hovering {
                Button("Delete") { state.delete(macro) }
                    .font(smallFont)
                    .buttonStyle(.link)
            }
            Text("\(macro.count) events")
                .font(smallFont)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { state.load(macro) }
    }
}

struct MacroControls: View {
    @ObservedObject var state: AppState
    @Binding var selection: MacroInfo.ID?

    static let emptyLibrary = "Nothing saved yet. Record something, then "
        + "save it here to keep it for later."

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingRow(label: "Capture") {
                Toggle("Keystrokes", isOn: $state.settings.captureKeys)
                Toggle("Clicks & scroll", isOn: $state.settings.captureClicks)
                Toggle("Movement", isOn: $state.settings.captureMoves)
            }
            .font(bodyFont)

            SettingRow(label: "Play at") {
                Slider(value: $state.settings.speed, in: 0.1...10)
                NumberField(value: $state.settings.speed, decimals: 2)
                Text("× speed")
                    .font(bodyFont)
                    .foregroundStyle(.secondary)
            }

            SettingRow(label: "Repeat") {
                TextField("", text: $state.settings.loops)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .font(bodyFont)
                    .frame(width: 64)
                Text("times · 0 means until you stop it")
                    .font(bodyFont)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack(spacing: 6) {
                Text("Saved")
                    .font(bodyFont)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Save this recording…") { state.saveRecording() }
                    .font(smallFont)
                    .buttonStyle(.link)
                    .disabled(state.eventCount == 0)
            }

            if state.macros.isEmpty {
                Text(Self.emptyLibrary)
                    .font(smallFont)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 58,
                           alignment: .topLeading)
            } else {
                List(state.macros, selection: $selection) { macro in
                    MacroRow(state: state, macro: macro,
                             isSelected: selection == macro.id)
                        .tag(macro.id)
                }
                .listStyle(.bordered)
                .frame(height: 92)

                Text("Double-click to load · point at a row to delete it")
                    .font(smallFont)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

// ─── hotkeys, kept out of the way until asked for ─────────────────
struct HotkeySheet: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    static let bindingHelp = "Click a key, then press the one you want. "
        + "Delete clears it, Esc cancels."

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Hotkeys")
                .font(bodyStrong)
            Text("These work anywhere, including full-screen games.")
                .font(smallFont)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(Action.allCases) { action in
                    HStack(spacing: 10) {
                        Text(action.title)
                            .font(bodyFont)
                            .frame(width: 186, alignment: .leading)
                        KeyBadge(state: state, action: action, width: 116)
                    }
                }
            }

            Text(Self.bindingHelp)
                .font(smallFont)
                .foregroundStyle(.secondary)

            Divider()

            HStack {
                Button("Reset to Defaults") {
                    let fresh = Settings()
                    state.settings.hotkeyCodes = fresh.hotkeyCodes
                    state.settings.hotkeyLabels = fresh.hotkeyLabels
                    state.saveNow()
                    state.refreshStatus()
                }
                .font(bodyFont)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .font(bodyFont)
            }
        }
        .padding(18)
        .frame(width: 400)
    }
}

/// One permission, its state, and the way to grant it.
struct PermissionRow: View {
    let name: String
    let purpose: String
    let granted: Bool
    let grant: () -> Void
    let reveal: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(granted ? Color.green : Color.secondary.opacity(0.45))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(bodyStrong)
                Text(purpose).font(smallFont).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if granted {
                Text("Allowed").font(smallFont).foregroundStyle(.green)
            } else {
                Button("Allow…") { grant(); reveal() }
                    .font(smallFont)
            }
        }
    }
}

/// Shown instead of the controls until Encore is actually allowed to work.
/// Nothing behind it runs, so there is nothing to tease.
struct PermissionGate: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StageLine(
                headline: "Encore needs your permission",
                detail: "It types and clicks on your behalf, and listens for "
                      + "your hotkeys. macOS requires you to allow both "
                      + "before either can happen.",
                caution: false)

            Divider()

            PermissionRow(
                name: "Accessibility",
                purpose: "lets Encore send keystrokes and clicks",
                granted: state.permissions.accessibility,
                grant: { state.requestAccessibility() },
                reveal: { state.openPrivacySettings("Privacy_Accessibility") })

            PermissionRow(
                name: "Input Monitoring",
                purpose: "lets Encore record what you do and hear its hotkeys",
                granted: state.permissions.inputMonitoring,
                grant: { state.requestInputMonitoring() },
                reveal: { state.openPrivacySettings("Privacy_ListenEvent") })

            Divider()

            Text("Repeating, recording, playback and hotkeys all stay switched "
                 + "off until both are allowed. Encore unlocks itself the "
                 + "moment they are — no relaunch needed. If Input Monitoring "
                 + "will not stick, quit Encore and open it again.")
                .font(smallFont)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// ─── the window ───────────────────────────────────────────────────
struct ModeButton: View {
    let mode: Mode
    @Binding var current: Mode

    var body: some View {
        let active = current == mode
        Group {
            if active {
                Button(mode.rawValue) { current = mode }
                    .buttonStyle(.borderedProminent)
                    .font(bodyStrong)
            } else {
                Button(mode.rawValue) { current = mode }
                    .buttonStyle(.bordered)
                    .font(bodyFont)
            }
        }
        .frame(width: 92)
    }
}

/// Something was just undone-able. Say so, offer the way back.
struct UndoBar: View {
    @ObservedObject var state: AppState

    var body: some View {
        if let offer = state.undoOffer {
            HStack(spacing: 10) {
                Text(offer.message)
                    .font(smallFont)
                Spacer()
                Button("Undo") { state.takeBack() }
                    .font(smallFont)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(
                cornerRadius: 8, style: .continuous))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

private enum AppVersion {
    static var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "4.1"
    }
}

private struct VersionHistorySheet: View {
    @Environment(\.dismiss) private var dismiss

    private let releases: [(version: String, note: String)] = [
        ("4.1", "Keeps the macOS permission identity stable across updates."),
        ("4.0", "Uses native macOS permission requests instead of a custom gate."),
        ("3.9", "Permissions now update as soon as macOS grants them."),
        ("3.8", "Added a built-in version history."),
        ("3.7", "Refined permission detection and the permission gate."),
        ("3.6", "Stopped repeated system permission prompts."),
        ("3.5", "Permission prompts now happen only when you choose Allow."),
        ("3.4", "Brought back the interval slider in seconds."),
        ("3.2", "Removed the autoclick interval ceiling."),
        ("3.1", "Added update checks, a running-logo glow, and start delay."),
        ("1.0", "First public Encore release.")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Encore")
                .font(bodyStrong)
            Text("Version \(AppVersion.current)")
                .font(smallFont)
                .foregroundStyle(.secondary)

            Divider()

            VStack(alignment: .leading, spacing: 11) {
                ForEach(releases, id: \.version) { release in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("v\(release.version)")
                            .font(bodyStrong)
                            .frame(width: 34, alignment: .leading)
                        Text(release.note)
                            .font(smallFont)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 400)
    }
}

struct RootView: View {
    @ObservedObject var state: AppState
    @State private var selection: MacroInfo.ID?
    @State private var showHotkeys = false
    @State private var showVersionHistory = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            UpdateBanner()
            HStack(spacing: 8) {
                if state.permissions.ready {
                    ForEach(Mode.allCases) { m in
                        ModeButton(mode: m, current: $state.mode)
                    }
                }
                Spacer()
                Button {
                    showVersionHistory = true
                } label: {
                    Text("v\\(AppVersion.current)")
                        .font(smallFont)
                }
                .buttonStyle(.link)
                if state.permissions.ready {
                    Button {
                        showHotkeys = true
                    } label: {
                        Text("Hotkeys")
                            .font(smallFont)
                    }
                    .buttonStyle(.link)
                }
            }
            switch state.mode {
            case .repeatKey:
                RepeatStage(state: state)
                RepeatControls(state: state)
            case .macro:
                MacroStage(state: state)
                MacroControls(state: state, selection: $selection)
            }

            Divider()
            footer

            if !state.permissions.ready {
                Text("Waiting for macOS to grant both permissions…")
                    .font(smallFont)
                    .foregroundStyle(.secondary)
            }
            UndoBar(state: state)
        }
        .padding(16)
        .frame(width: 520)
        .animation(.easeInOut(duration: 0.15), value: state.undoOffer?.id)
        .sheet(isPresented: $showHotkeys) { HotkeySheet(state: state) }
        .sheet(isPresented: $showVersionHistory) { VersionHistorySheet() }
        .onAppear {
            if let only = diagnosticTab {
                state.mode = only == 0 ? .repeatKey : .macro
            }
        }
    }

    @ViewBuilder private var footer: some View {
        switch state.mode {
        case .repeatKey:
            HStack(spacing: 10) {
                Button(state.isRepeating ? "Stop" : "Start") {
                    state.toggleRepeat()
                }
                .buttonStyle(.borderedProminent)
                .tint(state.isRepeating ? Color.red : Color.accentColor)
                .controlSize(.large)
                .frame(width: 120)
                .font(bodyFont)

                KeyBadge(state: state, action: .repeatKey)
                Text(state.crossModeNote ?? "or press this key anywhere")
                    .font(smallFont)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        case .macro:
            HStack(spacing: 8) {
                Button(state.isRecording ? "Stop" : "Record") {
                    state.toggleRecord()
                }
                .buttonStyle(.borderedProminent)
                .tint(state.isRecording ? Color.red : Color.accentColor)
                .controlSize(.large)
                .frame(width: 96)
                .font(bodyFont)
                KeyBadge(state: state, action: .record)

                Button(state.isPlaying ? "Stop" : "Play") {
                    state.togglePlay()
                }
                .buttonStyle(.borderedProminent)
                .tint(state.isPlaying ? Color.red : Color.accentColor)
                .controlSize(.large)
                .frame(width: 86)
                .font(bodyFont)
                .disabled(state.eventCount == 0 && !state.isPlaying)
                KeyBadge(state: state, action: .play)

                Spacer()
                Button("Clear") { state.clearRecording() }
                    .font(smallFont)
                    .buttonStyle(.link)
                    .disabled(state.eventCount == 0)
            }
        }
    }
}
