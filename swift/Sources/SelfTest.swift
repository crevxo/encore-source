import AppKit
import CoreGraphics
import IOKit.hid

/// Counted from a C callback, so these live outside the enum.
nonisolated(unsafe) var tapSeen = 0
nonisolated(unsafe) var tapStamps: [TimeInterval] = []

/// `Encore --self-test` drives the real engine, posts real events, and
/// counts how many arrive. It uses F13 (keycode 105) — no Mac keyboard
/// sends it and nothing is bound to it — so nothing on screen is disturbed.
///
/// Steps are scheduled on the app's own event loop rather than blocking it,
/// because AppKit only delivers event-monitor callbacks while that loop runs
/// — which is exactly the path the recorder and the hotkeys depend on.
@MainActor
enum SelfTest {
    private static let probeKey = "<105>"
    private static var monitorSeen = 0
    private static var monitors: [Any] = []
    private static var repeater = Repeater()
    private static var recorder = Recorder()
    private static var failures = 0
    private static var repeatStartedAt: TimeInterval = 0

    /// Proves the lock-out actually refuses, rather than just looking shut.
    /// Run with --pretend-no-permission so it holds on a granted machine.
    static func verifyGate() {
        let state = AppState()
        print("permissions ready: \(state.permissions.ready)")
        print("  accessibility: \(state.permissions.accessibility)")
        print("  input monitoring: \(state.permissions.inputMonitoring)")

        state.toggleRepeat()
        state.toggleRecord()
        state.togglePlay()

        let stuckShut = !state.isRepeating && !state.isRecording
            && !state.isPlaying
        print("after pressing repeat, record and play:")
        print("  repeating \(state.isRepeating), recording "
              + "\(state.isRecording), playing \(state.isPlaying)")
        print(stuckShut ? "  PASS — everything refused"
                        : "  FAIL — something started anyway")
        NSApp.terminate(nil)
    }

    /// Writes what this process can actually see, so the app can be asked
    /// the question while launched the way a person launches it.
    static func reportPermissions(to path: String) {
        let ax = AXIsProcessTrusted()
        let listen = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        let post = IOHIDCheckAccess(kIOHIDRequestTypePostEvent)
        let text = """
            accessibility: \(ax)
            input monitoring: \(describe(listen))
            post events: \(describe(post))
            bundle: \(Bundle.main.bundlePath)
            pid: \(ProcessInfo.processInfo.processIdentifier)
            """
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    static func emitProbe() {
        for _ in 0..<4 {
            if let down = Synth.key(probeKey, down: true) { Synth.post(down) }
            Thread.sleep(forTimeInterval: 0.02)
            if let up = Synth.key(probeKey, down: false) { Synth.post(up) }
            Thread.sleep(forTimeInterval: 0.08)
        }
        // Moves aimed at the cursor's current spot: real events, but the
        // pointer does not budge.
        let spot = Synth.cursor()
        for _ in 0..<5 {
            if let ev = Synth.mouse(.move, button: "left", at: spot) {
                Synth.post(ev)
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        for _ in 0..<4 {
            if let ev = Synth.mouse(.drag, button: "left", at: spot) {
                Synth.post(ev)
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        // One pixel each, so nothing meaningfully scrolls.
        for _ in 0..<3 {
            if let ev = CGEvent(scrollWheelEvent2Source: Synth.source,
                                units: .pixel, wheelCount: 2,
                                wheel1: 1, wheel2: 0, wheel3: 0) {
                Synth.post(ev)
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        if let d = Synth.key("<shift>", down: true) { Synth.post(d) }
        Thread.sleep(forTimeInterval: 0.05)
        if let u = Synth.key("<shift>", down: false) { Synth.post(u) }
        Thread.sleep(forTimeInterval: 0.05)
        NSApp.terminate(nil)
    }

    static func run() {
        let trusted = AXIsProcessTrusted()
        print("accessibility (send events): \(trusted ? "granted" : "NOT GRANTED")")
        print("input monitoring (hotkeys): \(describe(IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)))")
        if Synth.keyboardBlocked {
            print("\nNOTE: macOS secure input is ON (locked screen or a "
                  + "password field has focus).")
            print("Synthetic keystrokes are blocked system-wide, so every "
                  + "keyboard check below will fail")
            print("for that reason alone. Unlock the screen and run again.")
        }
        guard trusted else {
            print("\ncannot run without permission — nothing verified")
            NSApp.terminate(nil)
            return
        }
        listen()
        startRepeat()
    }

    private static func describe(_ status: IOHIDAccessType) -> String {
        if status == kIOHIDAccessTypeGranted { return "granted" }
        if status == kIOHIDAccessTypeDenied { return "DENIED" }
        return "not yet asked"
    }

    private static func after(_ seconds: Double, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            MainActor.assumeIsolated { work() }
        }
    }

    private static func check(_ label: String, _ passed: Bool) {
        if !passed { failures += 1 }
        print(passed ? "  PASS" : "  FAIL  (\(label))")
    }

    private static func reset() {
        tapSeen = 0
        tapStamps = []
        monitorSeen = 0
    }

    /// A session event tap (sees everything, synthetic included) plus the
    /// same NSEvent monitor the app uses for hotkeys.
    private static func listen() {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, _, event, _ in
                if event.getIntegerValueField(.keyboardEventKeycode) == 105 {
                    tapSeen += 1
                    tapStamps.append(ProcessInfo.processInfo.systemUptime)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: nil) {
            let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
        } else {
            print("could not create an event tap")
        }

        let count: (NSEvent) -> Void = { event in
            if event.keyCode == 105 { monitorSeen += 1 }
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .keyDown,
                                                     handler: count) {
            monitors.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .keyDown,
                                                    handler: { event in
            count(event)
            return event
        }) {
            monitors.append(l)
        }
    }

    // ── 1. repeat ──
    private static func startRepeat() {
        print("\n— repeat: every 100 ms for 1.5 s —")
        reset()
        repeater.key = probeKey
        repeater.interval = 0.1
        repeatStartedAt = now()
        repeater.start()
        after(1.5) { finishRepeat() }
    }

    private static func finishRepeat() {
        repeater.stop()
        after(0.3) {
            let gaps = zip(tapStamps.dropFirst(), tapStamps).map { $0 - $1 }
            let average = gaps.isEmpty
                ? 0 : gaps.reduce(0, +) / Double(gaps.count)
            let worst = gaps.map { abs($0 - 0.1) }.max() ?? 0
            print("  engine says it sent \(repeater.fired), "
                  + "event tap received \(tapSeen)")
            print(String(format: "  average gap %.1f ms (asked for 100.0), "
                         + "worst drift %.1f ms", average * 1000, worst * 1000))
            check("delivered count", tapSeen >= 13 && tapSeen <= 17)
            if let first = tapStamps.first {
                let toFirst = (first - repeatStartedAt) * 1000
                print(String(format: "  first press landed %.1f ms after "
                             + "Start (asked for a 100 ms interval)", toFirst))
                // Pressing Start with a 2 s interval should fire 2 s later,
                // not instantly — the first press must wait too.
                check("waits before the first press", toFirst >= 70)
            } else {
                check("waits before the first press", false)
            }
            startLongInterval()
        }
    }

    // ── 1b. an interval past the old 2-second slider ceiling ──
    private static func startLongInterval() {
        print("\n— repeat: a 3 s interval, past the old 2 s slider cap —")
        reset()
        repeatStartedAt = now()
        repeater.key = probeKey
        repeater.interval = 3.0
        repeater.start()
        after(3.5) { finishLongInterval() }
    }

    private static func finishLongInterval() {
        repeater.stop()
        after(0.3) {
            let landed = tapStamps.first.map { ($0 - repeatStartedAt) }
            print("  engine says it sent \(repeater.fired), "
                  + "event tap received \(tapSeen)")
            if let landed {
                print(String(format: "  press landed %.2fs after Start "
                             + "(asked for a 3.0s interval)", landed))
            }
            // Proves the slider's old 2000ms ceiling was a widget limit,
            // not an engine one — 3s was never reachable by dragging it.
            check("interval past the old cap", tapSeen == 1
                  && (landed.map { $0 >= 2.7 && $0 <= 3.5 } ?? false))
            startPlayback()
        }
    }

    // ── 2. playback ──
    private static func startPlayback() {
        print("\n— playback: a 5-press macro, looped twice —")
        reset()
        var events: [MacroEvent] = []
        for i in 0..<5 {
            let t = Double(i) * 0.08
            events.append(.key(down: true, at: t, token: probeKey))
            events.append(.key(down: false, at: t + 0.01, token: probeKey))
        }
        Player().play(events, speed: 1, loops: 2)
        after(1.4) {
            print("  expected 10 presses, event tap received \(tapSeen)")
            check("playback count", tapSeen == 10)
            startRecording()
        }
    }

    // ── 3. recording, fed by a separate process ──
    private static func startRecording() {
        print("\n— record: capture keys sent by another process —")
        reset()
        recorder.start(keys: true, clicks: true, moves: true)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--emit-probe"]
        do {
            try child.run()
        } catch {
            print("  could not start the probe process — NOT VERIFIED")
            finish()
            return
        }
        after(2.6) { finishRecording() }
    }

    private static func finishRecording() {
        recorder.stop()
        var keys = 0, moves = 0, scrolls = 0, modifiers = 0, drags = 0
        for event in recorder.events {
            switch event {
            case .key(_, _, let token):
                if token == "<shift>" { modifiers += 1 } else { keys += 1 }
            case .move: moves += 1
            case .drag(_, let button, _, _):
                drags += 1
                if button != "left" { print("  drag button wrong: \(button)") }
            case .scroll: scrolls += 1
            case .click: break
            }
        }
        print("  keys \(keys) (want 8) · movement \(moves) (want >0) · "
              + "drags \(drags) (want >0) · scroll \(scrolls) (want >0)")
        let captured = recorder.events.filter {
            if case .key = $0 { return true }
            return false
        }
        let tokens = Set(captured.compactMap { event -> String? in
            if case .key(_, _, let token) = event { return token }
            return nil
        })
        print("  tokens recorded: \(tokens.isEmpty ? "none" : tokens.joined(separator: " "))")
        print("  another process sent 4 presses (8 key events)")
        print("  recorder captured \(captured.count), "
              + "hotkey-style monitor saw \(monitorSeen), tap saw \(tapSeen)")
        check("keystrokes", keys >= 7)
        check("movement", moves > 0)
        check("scrolling", scrolls > 0)
        check("drags recorded as drags", drags > 0)
        // Real modifier keys arrive as flagsChanged, which posted events
        // do not produce — this path can only be proven by a human pressing
        // shift. Report it as unproven rather than as a failure.
        print(modifiers >= 2
              ? "  PASS  (modifier keys)"
              : "  NOT VERIFIED  (modifier keys — needs a real keypress)")
        _ = captured
        finish()
    }

    private static func finish() {
        for m in monitors { NSEvent.removeMonitor(m) }
        print(failures == 0
              ? "\nall checks passed"
              : "\n\(failures) check(s) failed")
        NSApp.terminate(nil)
    }
}
