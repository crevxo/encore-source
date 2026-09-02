import AppKit
import CoreGraphics
import Foundation

@inline(__always) func now() -> TimeInterval {
    ProcessInfo.processInfo.systemUptime      // monotonic
}

// ─── one recorded event ───────────────────────────────────────────
enum MacroEvent {
    case key(down: Bool, at: Double, token: String)
    case click(down: Bool, at: Double, button: String, x: Double, y: Double)
    case move(at: Double, x: Double, y: Double)
    case drag(at: Double, button: String, x: Double, y: Double)
    case scroll(at: Double, dx: Double, dy: Double)

    var at: Double {
        switch self {
        case .key(_, let t, _): return t
        case .click(_, let t, _, _, _): return t
        case .move(let t, _, _): return t
        case .drag(let t, _, _, _): return t
        case .scroll(let t, _, _): return t
        }
    }

    /// Same on-disk shape the app has always used, so old macros still load.
    var json: [Any] {
        switch self {
        case .key(let down, let t, let token):
            return [down ? "kd" : "ku", t, token]
        case .click(let down, let t, let button, let x, let y):
            return [down ? "md" : "mu", t, button, x, y]
        case .move(let t, let x, let y):
            return ["mv", t, x, y]
        case .drag(let t, let button, let x, let y):
            return ["dg", t, button, x, y]
        case .scroll(let t, let dx, let dy):
            return ["sc", t, dx, dy]
        }
    }

    static func from(_ raw: [Any]) -> MacroEvent? {
        guard raw.count >= 3, let tag = raw[0] as? String,
              let t = (raw[1] as? NSNumber)?.doubleValue else { return nil }
        switch tag {
        case "kd", "ku":
            guard let token = raw[2] as? String else { return nil }
            return .key(down: tag == "kd", at: t, token: token)
        case "md", "mu":
            guard raw.count >= 5, let button = raw[2] as? String,
                  let x = (raw[3] as? NSNumber)?.doubleValue,
                  let y = (raw[4] as? NSNumber)?.doubleValue else { return nil }
            return .click(down: tag == "md", at: t, button: button, x: x, y: y)
        case "dg":
            guard raw.count >= 5, let button = raw[2] as? String,
                  let x = (raw[3] as? NSNumber)?.doubleValue,
                  let y = (raw[4] as? NSNumber)?.doubleValue else { return nil }
            return .drag(at: t, button: button, x: x, y: y)
        case "sc":
            guard raw.count >= 4,
                  let dx = (raw[2] as? NSNumber)?.doubleValue,
                  let dy = (raw[3] as? NSNumber)?.doubleValue else { return nil }
            return .scroll(at: t, dx: dx, dy: dy)
        case "mv":
            guard raw.count >= 4,
                  let x = (raw[2] as? NSNumber)?.doubleValue,
                  let y = (raw[3] as? NSNumber)?.doubleValue else { return nil }
            return .move(at: t, x: x, y: y)
        default:
            return nil
        }
    }

    var logLine: String {
        switch self {
        case .key(let down, let t, let token):
            return String(format: "%6.2fs  %@  %@", t, down ? "key ↓" : "key ↑",
                          token)
        case .click(let down, let t, let button, let x, let y):
            return String(format: "%6.2fs  %@ %@  %.0f, %.0f", t,
                          down ? "click ↓" : "click ↑", button, x, y)
        case .move(let t, let x, let y):
            return String(format: "%6.2fs  move   %.0f, %.0f", t, x, y)
        case .drag(let t, let button, let x, let y):
            return String(format: "%6.2fs  drag %@  %.0f, %.0f", t, button, x, y)
        case .scroll(let t, let dx, let dy):
            return String(format: "%6.2fs  scroll %.0f, %.0f", t, dx, dy)
        }
    }
}

enum MacroFile {
    static func load(_ url: URL) throws -> [MacroEvent] {
        let data = try Data(contentsOf: url)
        let raw = try JSONSerialization.jsonObject(with: data) as? [[Any]] ?? []
        return raw.compactMap(MacroEvent.from)
    }

    static func save(_ events: [MacroEvent], to url: URL) throws {
        let raw = events.map(\.json)
        let data = try JSONSerialization.data(withJSONObject: raw)
        try data.write(to: url)
    }

    static func eventCount(_ url: URL) -> Int? {
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [[Any]]
        else { return nil }
        return raw.count
    }
}

// ─── repeat one key or click ──────────────────────────────────────
final class Repeater {
    static let defaultLagLimit: TimeInterval = 2
    var key = "e"
    var interval = 0.05
    var jitter = 0.0
    var hold = 0.0
    var clickMode = false
    var clickButton = "left"
    var stopOnLag = true
    /// How long a scheduling stall has to last before giving up.
    var lagLimit: TimeInterval = Repeater.defaultLagLimit
    private let stateLock = NSLock()
    private var _running = false
    var running: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return _running
    }
    /// How many repeats have actually gone out, and when the next one is
    /// due. The interface reads these to show the work as it happens.
    /// Written on the repeat thread, read on the main actor for the live
    /// display, so both go through a lock.
    private let counterLock = NSLock()
    private var _fired = 0
    private var _nextDue: TimeInterval = 0
    private var _stoppedForLag = false

    var fired: Int {
        counterLock.lock(); defer { counterLock.unlock() }
        return _fired
    }

    var nextDue: TimeInterval {
        counterLock.lock(); defer { counterLock.unlock() }
        return _nextDue
    }

    var stoppedForLag: Bool {
        counterLock.lock(); defer { counterLock.unlock() }
        return _stoppedForLag
    }

    func toggle() { running ? stop() : start() }
    func stop() {
        stateLock.lock(); _running = false; stateLock.unlock()
    }

    func start() {
        guard !running else { return }
        // Build the two events once — the loop only re-posts them.
        let down: CGEvent?
        let up: CGEvent?
        if clickMode {
            let p = Synth.cursor()
            down = Synth.mouse(.down, button: clickButton, at: p)
            up = Synth.mouse(.up, button: clickButton, at: p)
        } else {
            down = Synth.key(key, down: true)
            up = Synth.key(key, down: false)
        }
        guard let downEvent = down, let upEvent = up else { return }
        counterLock.lock()
        _fired = 0
        _nextDue = now()
        _stoppedForLag = false
        counterLock.unlock()
        stateLock.lock(); _running = true; stateLock.unlock()
        let thread = Thread { [self] in loop(downEvent, upEvent) }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func loop(_ down: CGEvent, _ up: CGEvent) {
        let interval = self.interval, jitter = self.jitter, hold = self.hold
        let click = self.clickMode
        let stopOnLag = self.stopOnLag
        let lagLimit = self.lagLimit
        var due = now()
        while isRunning {
            // Wait out the interval before every press, the first one
            // included — pressing Start with a 2s interval should fire 2s
            // later, not instantly.
            var period = interval + hold
            if jitter > 0 { period += Double.random(in: -jitter...jitter) }
            period = max(0, period)
            due += period
            let gap = due - now()
            if gap > 0 {
                counterLock.lock(); _nextDue = due; counterLock.unlock()
                Thread.sleep(forTimeInterval: gap)
            } else {
                if stopOnLag && -gap >= lagLimit {
                    stopForLag()
                    return
                }
                // The machine was busy. Resume at the requested rate rather
                // than firing a catch-up burst to "make up" lost repeats.
                due = now() + period
                counterLock.lock(); _nextDue = due; counterLock.unlock()
                if period > 0 { Thread.sleep(forTimeInterval: period) }
            }
            guard isRunning else { return }
            if stopOnLag && now() - due >= lagLimit {
                stopForLag()
                return
            }

            if click {
                let p = Synth.cursor()      // click wherever the cursor is
                down.location = p
                up.location = p
            }
            Synth.post(down)
            if hold > 0 { Thread.sleep(forTimeInterval: hold) }
            Synth.post(up)
            counterLock.lock(); _fired += 1; counterLock.unlock()
        }
    }

    private func stopForLag() {
        stateLock.lock(); _running = false; stateLock.unlock()
        counterLock.lock()
        _stoppedForLag = true
        _nextDue = 0
        counterLock.unlock()
    }

    private var isRunning: Bool { running }
}

// ─── record ───────────────────────────────────────────────────────
final class Recorder {
    private(set) var events: [MacroEvent] = []
    private(set) var recording = false
    private var monitors: [Any] = []
    private var t0: TimeInterval = 0
    private var lastMove: TimeInterval = 0
    private let moveMinGap = 0.02

    func clear() { events = [] }
    func replace(_ new: [MacroEvent]) { events = new }

    /// Wall-clock length of what is currently held.
    var duration: Double { events.last?.at ?? 0 }

    func start(keys: Bool, clicks: Bool, moves: Bool) {
        guard !recording else { return }
        events = []
        t0 = now()
        lastMove = 0
        recording = true
        var mask = NSEvent.EventTypeMask()
        // flagsChanged carries shift/command/option/control — without it a
        // shortcut like command-C records only the C.
        if keys { mask.formUnion([.keyDown, .keyUp, .flagsChanged]) }
        if clicks {
            mask.formUnion([.leftMouseDown, .leftMouseUp,
                            .rightMouseDown, .rightMouseUp,
                            .otherMouseDown, .otherMouseUp,
                            .scrollWheel])
        }
        // Moving with a button held is a drag, not a move — a recorder that
        // only watches mouseMoved captures nothing while you drag.
        if moves {
            mask.formUnion([.mouseMoved, .leftMouseDragged,
                            .rightMouseDragged, .otherMouseDragged])
        }

        let handler: (NSEvent) -> Void = { [self] event in
            capture(event)
        }
        monitors = []
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask,
                                                     handler: handler) {
            monitors.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask,
                                                    handler: { event in
            handler(event)
            return event
        }) {
            monitors.append(l)
        }
    }

    private func capture(_ event: NSEvent) {
        let t = now() - t0
        func point() -> (Double, Double) {
            let p = event.cgEvent?.location ?? Synth.cursor()
            return (Double(p.x), Double(p.y))
        }
        func token() -> String {
            let vk = CGKeyCode(event.keyCode)
            if let known = Keys.vkToToken[vk] { return known }
            let chars = event.charactersIgnoringModifiers ?? ""
            return chars.isEmpty ? "<\(vk)>" : chars
        }
        switch event.type {
        case .keyDown: events.append(.key(down: true, at: t, token: token()))
        case .keyUp: events.append(.key(down: false, at: t, token: token()))
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let (x, y) = point()
            events.append(.click(down: true, at: t,
                                 button: Self.name(event.type), x: x, y: y))
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            let (x, y) = point()
            events.append(.click(down: false, at: t,
                                 button: Self.name(event.type), x: x, y: y))
        case .flagsChanged:
            let vk = CGKeyCode(event.keyCode)
            guard let token = Keys.vkToToken[vk],
                  let flag = Keys.modifierFlags[vk] else { return }
            let live = CGEventFlags(rawValue:
                UInt64(event.modifierFlags.rawValue))
            events.append(.key(down: live.contains(flag), at: t, token: token))
        case .scrollWheel:
            let dx = Double(event.scrollingDeltaX)
            let dy = Double(event.scrollingDeltaY)
            guard dx != 0 || dy != 0 else { return }
            events.append(.scroll(at: t, dx: dx, dy: dy))
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged,
             .otherMouseDragged:
            let n = now()
            guard n - lastMove >= moveMinGap else { return }
            lastMove = n
            let (x, y) = point()
            switch event.type {
            case .leftMouseDragged:
                events.append(.drag(at: t, button: "left", x: x, y: y))
            case .rightMouseDragged:
                events.append(.drag(at: t, button: "right", x: x, y: y))
            case .otherMouseDragged:
                events.append(.drag(at: t, button: "middle", x: x, y: y))
            default:
                events.append(.move(at: t, x: x, y: y))
            }
        default: break
        }
    }

    private static func name(_ type: NSEvent.EventType) -> String {
        switch type {
        case .rightMouseDown, .rightMouseUp: return "right"
        case .otherMouseDown, .otherMouseUp: return "middle"
        default: return "left"
        }
    }

    func stop() {
        guard recording else { return }
        recording = false
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
        stripHotkeyPresses()
    }

    /// Drops the hotkey presses that started and stopped the recording:
    /// an orphan key release at the front, an orphan key press at the back.
    private func stripHotkeyPresses() {
        func strip(_ list: [MacroEvent], dropping orphanIsDown: Bool)
            -> [MacroEvent] {
            var counts = [String: Int]()
            var keep = [MacroEvent]()
            keep.reserveCapacity(list.count)
            for e in list {
                guard case .key(let down, _, let token) = e else {
                    keep.append(e)
                    continue
                }
                if down != orphanIsDown {
                    counts[token, default: 0] += 1
                    keep.append(e)
                } else if (counts[token] ?? 0) > 0 {
                    counts[token]! -= 1
                    keep.append(e)
                }
            }
            return keep
        }
        let forward = strip(events, dropping: false)          // orphan key-ups
        let backward = strip(forward.reversed(), dropping: true)
        events = backward.reversed()
    }
}

// ─── play back ────────────────────────────────────────────────────
final class Player {
    private let stateLock = NSLock()
    private var _playing = false
    private var _loopIndex = 0
    private var _loopTotal = 0
    private var _stepIndex = 0
    private var _stepCount = 0
    /// Synthesized keys can still be in flight when playback ends — ignore
    /// hotkeys briefly so a macro can't re-trigger itself.
    private var _graceUntil: TimeInterval = 0

    var playing: Bool { withState { _playing } }
    var loopIndex: Int { withState { _loopIndex } }
    var loopTotal: Int { withState { _loopTotal } }
    var stepIndex: Int { withState { _stepIndex } }
    var stepCount: Int { withState { _stepCount } }
    var graceUntil: TimeInterval { withState { _graceUntil } }

    func stop() { withState { _playing = false } }

    func play(_ events: [MacroEvent], speed: Double, loops: Int) {
        guard !playing, !events.isEmpty else { return }
        let steps = Self.compile(events, speed: speed)
        guard !steps.isEmpty else { return }
        let started = withState { () -> Bool in
            guard !_playing else { return false }
            _playing = true
            _loopTotal = loops
            _loopIndex = 0
            _stepIndex = 0
            _stepCount = steps.count
            return true
        }
        guard started else { return }
        let thread = Thread { [self] in run(steps, loops: loops) }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Turns saved events into ready-to-post CGEvents once, so a looping
    /// macro never re-parses a key name or allocates an event again.
    private static func compile(_ events: [MacroEvent],
                                speed: Double) -> [(at: Double, ev: CGEvent)] {
        let speed = max(0.01, speed)
        var out = [(at: Double, ev: CGEvent)]()
        out.reserveCapacity(events.count)
        var flags = CGEventFlags()
        for e in events {
            let t = e.at / speed
            switch e {
            case .key(let down, _, let token):
                let vk = Synth.resolve(token).vk
                if let vk, let mod = Keys.modifierFlags[vk] {
                    if down { flags.formUnion(mod) } else { flags.subtract(mod) }
                }
                if let ev = Synth.key(token, down: down, flags: flags) {
                    out.append((t, ev))
                }
            case .click(let down, _, let button, let x, let y):
                if let ev = Synth.mouse(down ? .down : .up, button: button,
                                        at: CGPoint(x: x, y: y)) {
                    out.append((t, ev))
                }
            case .move(_, let x, let y):
                if let ev = Synth.mouse(.move, button: "left",
                                        at: CGPoint(x: x, y: y)) {
                    out.append((t, ev))
                }
            case .drag(_, let button, let x, let y):
                if let ev = Synth.mouse(.drag, button: button,
                                        at: CGPoint(x: x, y: y)) {
                    out.append((t, ev))
                }
            case .scroll(_, let dx, let dy):
                if let ev = CGEvent(scrollWheelEvent2Source: Synth.source,
                                    units: .pixel, wheelCount: 2,
                                    wheel1: Self.wheel(dy),
                                    wheel2: Self.wheel(dx),
                                    wheel3: 0) {
                    out.append((t, ev))
                }
            }
        }
        return out
    }

    /// Trackpads report fractional pixels. Truncating would turn a slow,
    /// precise scroll into a stream of zeroes, so round and keep the sign.
    private static func wheel(_ delta: Double) -> Int32 {
        let rounded = delta.rounded()
        if rounded != 0 { return Int32(rounded) }
        return delta > 0 ? 1 : (delta < 0 ? -1 : 0)
    }

    private func run(_ steps: [(at: Double, ev: CGEvent)], loops: Int) {
        defer {
            withState {
                _playing = false
                _graceUntil = now() + 0.6
            }
        }
        let infinite = loops <= 0
        var count = 0
        while playing && (infinite || count < loops) {
            withState { _loopIndex = count + 1 }
            let start = now()
            for (index, step) in steps.enumerated() {
                withState { _stepIndex = index + 1 }
                while true {
                    let gap = start + step.at - now()
                    if gap <= 0 { break }
                    if !playing { return }
                    Thread.sleep(forTimeInterval: min(gap, 0.02))
                }
                if !playing { return }
                Synth.post(step.ev)
            }
            count += 1
        }
    }

    private func withState<T>(_ work: () -> T) -> T {
        stateLock.lock(); defer { stateLock.unlock() }
        return work()
    }
}
