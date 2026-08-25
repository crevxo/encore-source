import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// One table of special keys, three lookups derived from it.
enum Keys {
    /// (virtual keycode, name used in saved macro files, on-screen label)
    static let special: [(vk: CGKeyCode, name: String, label: String)] = [
        (122, "f1", "F1"), (120, "f2", "F2"), (99, "f3", "F3"),
        (118, "f4", "F4"), (96, "f5", "F5"), (97, "f6", "F6"),
        (98, "f7", "F7"), (100, "f8", "F8"), (101, "f9", "F9"),
        (109, "f10", "F10"), (103, "f11", "F11"), (111, "f12", "F12"),
        (115, "home", "Home"), (119, "end", "End"),
        (116, "page_up", "Page Up"), (121, "page_down", "Page Down"),
        (53, "esc", "Esc"), (49, "space", "Space"), (36, "enter", "Return"),
        (48, "tab", "Tab"), (51, "backspace", "Delete"),
        (117, "delete", "Fwd Delete"),
        (126, "up", "↑"), (125, "down", "↓"),
        (123, "left", "←"), (124, "right", "→"),
        (56, "shift", "Shift"), (60, "shift_r", "Right Shift"),
        (59, "ctrl", "Control"), (62, "ctrl_r", "Right Control"),
        (58, "alt", "Option"), (61, "alt_r", "Right Option"),
        (55, "cmd", "Command"), (54, "cmd_r", "Right Command"),
        (57, "caps_lock", "Caps Lock"),
    ]

    static let nameToVK: [String: CGKeyCode] = {
        var m = [String: CGKeyCode]()
        for k in special { m[k.name] = k.vk }
        m["return"] = 36          // alias seen in older saved macros
        return m
    }()

    static let vkToToken: [CGKeyCode: String] = {
        var m = [CGKeyCode: String]()
        for k in special { m[k.vk] = "<\(k.name)>" }
        return m
    }()

    static let vkToLabel: [CGKeyCode: String] = {
        var m = [CGKeyCode: String]()
        for k in special { m[k.vk] = k.label }
        return m
    }()

    /// US layout: character → (virtual keycode, needs shift)
    static let charToVK: [Character: (vk: CGKeyCode, shift: Bool)] = {
        var m = [Character: (CGKeyCode, Bool)]()
        let letters: [(String, [CGKeyCode])] = [
            ("asdfhgzxcv", [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]),
            ("bqwerytu", [11, 12, 13, 14, 15, 16, 17, 32]),
            ("io", [34, 31]), ("p", [35]), ("lj", [37, 38]), ("k", [40]),
            ("n", [45]), ("m", [46]),
        ]
        for (chars, vks) in letters {
            for (c, vk) in zip(chars, vks) {
                m[c] = (vk, false)
                if let up = c.uppercased().first { m[up] = (vk, true) }
            }
        }
        let pairs: [(Character, CGKeyCode, Character)] = [
            ("1", 18, "!"), ("2", 19, "@"), ("3", 20, "#"), ("4", 21, "$"),
            ("5", 23, "%"), ("6", 22, "^"), ("7", 26, "&"), ("8", 28, "*"),
            ("9", 25, "("), ("0", 29, ")"), ("-", 27, "_"), ("=", 24, "+"),
            ("[", 33, "{"), ("]", 30, "}"), ("\\", 42, "|"), (";", 41, ":"),
            ("'", 39, "\""), (",", 43, "<"), (".", 47, ">"), ("/", 44, "?"),
            ("`", 50, "~"),
        ]
        for (plain, vk, shifted) in pairs {
            m[plain] = (vk, false)
            m[shifted] = (vk, true)
        }
        return m
    }()

    static let modifierFlags: [CGKeyCode: CGEventFlags] = [
        56: .maskShift, 60: .maskShift,
        59: .maskControl, 62: .maskControl,
        58: .maskAlternate, 61: .maskAlternate,
        55: .maskCommand, 54: .maskCommand,
        57: .maskAlphaShift,
    ]

    /// Human label for a key the user just pressed while binding a hotkey.
    static func label(vk: CGKeyCode, characters: String) -> String {
        if let known = vkToLabel[vk] { return known }
        let trimmed = characters.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed.uppercased() }
        return "key \(vk)"
    }
}

enum MouseKind { case down, up, move, drag }

/// Builds and posts CGEvents. Events are built once and re-posted, so the
/// hot loops allocate nothing.
enum Synth {
    static let source = CGEventSource(stateID: .hidSystemState)

    static let mouseTypes: [String: (down: CGEventType, up: CGEventType,
                                     drag: CGEventType,
                                     button: CGMouseButton)] = [
        "left": (.leftMouseDown, .leftMouseUp, .leftMouseDragged, .left),
        "right": (.rightMouseDown, .rightMouseUp, .rightMouseDragged, .right),
        "middle": (.otherMouseDown, .otherMouseUp, .otherMouseDragged, .center),
    ]

    /// macOS refuses synthetic keystrokes while "secure input" is on —
    /// the screen is locked, a password field has focus, or Terminal has
    /// Secure Keyboard Entry enabled. Clicks still get through. Without
    /// surfacing this, key repeat and hotkeys just quietly do nothing.
    static var keyboardBlocked: Bool { IsSecureEventInputEnabled() }

    static func cursor() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    /// Saved token → (keycode, extra flags, literal text to type instead).
    static func resolve(_ token: String)
        -> (vk: CGKeyCode?, flags: CGEventFlags, literal: String?) {
        if token.hasPrefix("<") && token.hasSuffix(">") && token.count > 2 {
            let name = String(token.dropFirst().dropLast())
            if let vk = Keys.nameToVK[name] { return (vk, [], nil) }
            if let raw = UInt16(name) { return (CGKeyCode(raw), [], nil) }
            return (nil, [], nil)
        }
        if token.count == 1, let c = token.first, let hit = Keys.charToVK[c] {
            return (hit.vk, hit.shift ? .maskShift : [], nil)
        }
        return (nil, [], token)          // unknown → send as literal text
    }

    static func key(_ token: String, down: Bool,
                    flags: CGEventFlags = []) -> CGEvent? {
        let (vk, extra, literal) = resolve(token)
        if vk == nil && literal == nil { return nil }
        guard let ev = CGEvent(keyboardEventSource: source,
                               virtualKey: vk ?? 0, keyDown: down)
        else { return nil }
        ev.flags = flags.union(extra)
        if vk == nil, let literal {
            let utf16 = Array(literal.utf16)
            ev.keyboardSetUnicodeString(stringLength: utf16.count,
                                        unicodeString: utf16)
        }
        return ev
    }

    static func mouse(_ kind: MouseKind, button: String,
                      at point: CGPoint) -> CGEvent? {
        if kind == .move {
            return CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                           mouseCursorPosition: point, mouseButton: .left)
        }
        let spec = mouseTypes[button] ?? mouseTypes["left"]!
        let type: CGEventType
        switch kind {
        case .down: type = spec.down
        case .up: type = spec.up
        default: type = spec.drag
        }
        guard let ev = CGEvent(mouseEventSource: source, mouseType: type,
                               mouseCursorPosition: point,
                               mouseButton: spec.button)
        else { return nil }
        // A drag is a continuation of an existing press, not a new click.
        if kind != .drag {
            ev.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        return ev
    }

    @inline(__always)
    static func post(_ event: CGEvent) {
        event.post(tap: .cghidEventTap)
    }
}
