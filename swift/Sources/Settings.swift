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
        func value<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            try? c.decode(T.self, forKey: key)
        }
        var defaults = Settings()
        for (k, v) in value([String: Int].self, .hotkeyCodes) ?? [:] {
            defaults.hotkeyCodes[k] = v
        }
        for (k, v) in value([String: String].self, .hotkeyLabels) ?? [:] {
            defaults.hotkeyLabels[k] = v
        }
        hotkeyCodes = defaults.hotkeyCodes
        hotkeyLabels = defaults.hotkeyLabels
        repeatKey = value(String.self, .repeatKey) ?? "e"
        interval = value(Double.self, .interval) ?? 50
        jitter = value(Double.self, .jitter) ?? 0
        hold = value(Double.self, .hold) ?? 0
        clickMode = value(Bool.self, .clickMode) ?? false
        clickButton = value(String.self, .clickButton) ?? "left"
        stopOnLag = value(Bool.self, .stopOnLag) ?? true
        lagLimit = value(Double.self, .lagLimit) ?? 2
        speed = value(Double.self, .speed) ?? 1
        loops = value(String.self, .loops) ?? "1"
        captureKeys = value(Bool.self, .captureKeys) ?? true
        captureClicks = value(Bool.self, .captureClicks) ?? true
        captureMoves = value(Bool.self, .captureMoves) ?? false
    }

    static func load() -> Settings {
        guard let data = try? Data(contentsOf: Paths.settingsFile),
              let s = try? JSONDecoder().decode(Settings.self, from: data)
        else { return Settings() }
        return s
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: Paths.settingsFile, options: .atomic)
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
