import Foundation

enum Paths {
    static let appDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Encore")
    static let macroDir = appDir.appendingPathComponent("macros")
    static let settingsFile = appDir.appendingPathComponent("settings.json")

    static func ensure() {
        try? FileManager.default.createDirectory(at: macroDir,
                                                 withIntermediateDirectories: true)
    }
}

/// Actions that can carry a global hotkey.
enum Action: String, CaseIterable, Identifiable {
    case repeatKey = "spam"
    case record = "rec"
    case play = "play"
    case stopAll = "stop"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .repeatKey: return "Start / stop repeat"
        case .record: return "Start / stop recording"
        case .play: return "Start / stop playback"
        case .stopAll: return "Stop everything"
        }
    }
}

/// Saved to the same settings.json the app has always used, so existing
/// preferences and hotkeys carry straight over.
struct Settings: Codable, Equatable {
    var hotkeyCodes: [String: Int] = ["spam": 30, "rec": 33,
                                      "play": 42, "stop": 39]
    var hotkeyLabels: [String: String] = ["spam": "]", "rec": "[",
                                          "play": "\\", "stop": "'"]
    var repeatKey = "e"
    var interval: Double = 50
    var jitter: Double = 0
    var hold: Double = 0
    var clickMode = false
    var clickButton = "left"
    var stopOnLag = true
    /// Seconds of scheduling stall before the failsafe trips.
    var lagLimit: Double = 2
    var speed: Double = 1
    var loops = "1"
    var captureKeys = true
    var captureClicks = true
    var captureMoves = false

    enum CodingKeys: String, CodingKey {
        case hotkeyCodes = "hk_keycodes"
        case hotkeyLabels = "hk_labels"
        case repeatKey = "spam_key"
        case interval, jitter, hold
        case clickMode = "click_mode"
        case clickButton = "click_button"
        case stopOnLag = "stop_on_lag"
        case lagLimit = "lag_limit"
        case speed, loops
        case captureKeys = "cap_keys"
        case captureClicks = "cap_clicks"
        case captureMoves = "cap_moves"
    }

    init() {}

    /// Every field optional: a partial or older file still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var defaults = Settings()
        for (k, v) in try c.decodeIfPresent([String: Int].self,
                                            forKey: .hotkeyCodes) ?? [:] {
            defaults.hotkeyCodes[k] = v
        }
        for (k, v) in try c.decodeIfPresent([String: String].self,
                                            forKey: .hotkeyLabels) ?? [:] {
            defaults.hotkeyLabels[k] = v
        }
        hotkeyCodes = defaults.hotkeyCodes
        hotkeyLabels = defaults.hotkeyLabels
        repeatKey = try c.decodeIfPresent(String.self, forKey: .repeatKey) ?? "e"
        interval = try c.decodeIfPresent(Double.self, forKey: .interval) ?? 50
        jitter = try c.decodeIfPresent(Double.self, forKey: .jitter) ?? 0
        hold = try c.decodeIfPresent(Double.self, forKey: .hold) ?? 0
        clickMode = try c.decodeIfPresent(Bool.self, forKey: .clickMode) ?? false
        clickButton = try c.decodeIfPresent(String.self,
                                            forKey: .clickButton) ?? "left"
        stopOnLag = try c.decodeIfPresent(Bool.self, forKey: .stopOnLag) ?? true
        lagLimit = try c.decodeIfPresent(Double.self, forKey: .lagLimit) ?? 2
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1
        loops = try c.decodeIfPresent(String.self, forKey: .loops) ?? "1"
        captureKeys = try c.decodeIfPresent(Bool.self, forKey: .captureKeys) ?? true
        captureClicks = try c.decodeIfPresent(Bool.self,
                                              forKey: .captureClicks) ?? true
        captureMoves = try c.decodeIfPresent(Bool.self,
                                             forKey: .captureMoves) ?? false
    }

    static func load() -> Settings {
        guard let data = try? Data(contentsOf: Paths.settingsFile),
              let s = try? JSONDecoder().decode(Settings.self, from: data)
        else { return Settings() }
        return s
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: Paths.settingsFile)
    }

    func label(_ action: Action) -> String {
        hotkeyLabels[action.rawValue] ?? "—"
    }

    func code(_ action: Action) -> Int {
        hotkeyCodes[action.rawValue] ?? -1
    }

    mutating func bind(_ action: Action, code: Int, label: String) {
        // A key drives one action only — take it from whoever had it.
        for other in Action.allCases where other != action
            && hotkeyCodes[other.rawValue] == code {
            hotkeyCodes[other.rawValue] = -1
            hotkeyLabels[other.rawValue] = "—"
        }
        hotkeyCodes[action.rawValue] = code
        hotkeyLabels[action.rawValue] = label
    }

    mutating func unbind(_ action: Action) {
        hotkeyCodes[action.rawValue] = -1
        hotkeyLabels[action.rawValue] = "—"
    }
}
