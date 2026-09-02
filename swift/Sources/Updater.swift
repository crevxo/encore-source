import AppKit
import Security
import SwiftUI

/// Checks GitHub Releases for a newer build and, if the user asks for it,
/// replaces this app in place. There is no Sparkle framework and no paid
/// Apple developer certificate behind Encore, so nothing here ever
/// downloads or swaps anything on its own — the background check only
/// ever looks, and only "Update" acts.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    /// crevxo/encore — lowercase, matching the app name.
    private static let repo = "crevxo/encore"
    private static let appName = "Encore"

    @Published private(set) var available: (version: String, url: URL)?
    @Published private(set) var updating = false
    @Published private(set) var updateFailed = false
    private var dismissedThisLaunch = false

    private init() {}

    // ── check ──
    func checkOnLaunch() {
        guard !dismissedThisLaunch, available == nil else { return }
        Task { await check() }
    }

    private func check() async {
        struct Asset: Decodable { let name: String; let browser_download_url: String }
        struct Release: Decodable { let tag_name: String; let assets: [Asset] }

        guard let apiURL = URL(string:
            "https://api.github.com/repos/\(Self.repo)/releases/latest")
        else { return }
        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 6
        request.setValue("application/vnd.github+json",
                         forHTTPHeaderField: "Accept")

        // Anything going wrong here — no internet, GitHub down, rate
        // limited — is fine to just skip. This is a convenience, never a
        // dependency, so it never surfaces an error of its own.
        guard let (data, response) = try? await URLSession.shared.data(
                for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let release = try? JSONDecoder().decode(Release.self, from: data)
        else { return }
        guard let asset = release.assets.first(where: {
            $0.name.hasSuffix(".zip")
        }), let downloadURL = URL(string: asset.browser_download_url)
        else { return }
        guard isNewer(release.tag_name, than: currentVersion()) else { return }

        available = (release.tag_name, downloadURL)
    }

    private func currentVersion() -> String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
            ?? "0"
    }

    /// Compared as numeric components, not text, so "3.10" reads as newer
    /// than "3.9" instead of alphabetically less. Tolerates either side
    /// having a leading "v" or not.
    private func isNewer(_ remote: String, than local: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            let trimmed = s.hasPrefix("v") || s.hasPrefix("V")
                ? String(s.dropFirst()) : s
            return trimmed.split(separator: ".").map { Int($0) ?? 0 }
        }
        let r = parts(remote), l = parts(local)
        for i in 0..<max(r.count, l.count) {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }

    func dismiss() {
        available = nil
        dismissedThisLaunch = true
    }

    // ── update ──
    enum UpdateError: Error { case malformed, untrusted, toolFailed }

    func performUpdate() {
        guard let available, !updating else { return }
        updating = true
        updateFailed = false
        let url = available.url
        // The unzip step blocks the thread it runs on, so it runs off the
        // main actor entirely; only the final AppKit call needs to hop back.
        Task.detached(priority: .userInitiated) {
            do {
                try await Self.install(from: url)
            } catch {
                await MainActor.run {
                    self.updating = false
                    self.updateFailed = true
                }
            }
        }
    }

    private static func install(from url: URL) async throws {
        let (tempZip, _) = try await URLSession.shared.download(from: url)
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("EncoreUpdate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: work, withIntermediateDirectories: true)
        let zipPath = work.appendingPathComponent("update.zip")
        try FileManager.default.moveItem(at: tempZip, to: zipPath)

        // ditto (not /usr/bin/unzip) preserves the bundle correctly.
        try run("/usr/bin/ditto", ["-x", "-k", zipPath.path, work.path])

        let items = try FileManager.default.contentsOfDirectory(
            at: work, includingPropertiesForKeys: nil)
        guard let newApp = items.first(where: { $0.pathExtension == "app" })
        else { throw UpdateError.malformed }
        try verify(newApp)

        let target = "/Applications/\(appName).app"
        let script = helperScript()
        let scriptURL = work.appendingPathComponent("apply.sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        // Detached: it has to keep running after this process quits.
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/bash")
        helper.arguments = [scriptURL.path, newApp.path, target, work.path]
        try helper.run()

        await MainActor.run { NSApp.terminate(nil) }
    }

    /// Refuse a bundle unless it is both well-formed and signed by the same
    /// identity as the running copy.
    private static func verify(_ app: URL) throws {
        let infoPlist = app.appendingPathComponent("Contents/Info.plist")
        guard let dict = NSDictionary(contentsOf: infoPlist),
              let executable = dict["CFBundleExecutable"] as? String
        else { throw UpdateError.malformed }
        let exePath = app
            .appendingPathComponent("Contents/MacOS/\(executable)").path
        guard FileManager.default.isExecutableFile(atPath: exePath) else {
            throw UpdateError.malformed
        }

        var current: SecStaticCode?
        var candidate: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL,
                                          [], &current) == errSecSuccess,
              SecStaticCodeCreateWithPath(app as CFURL,
                                          [], &candidate) == errSecSuccess,
              let current, let candidate else {
            throw UpdateError.untrusted
        }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(current, [], &requirement)
                == errSecSuccess,
              let requirement,
              SecStaticCodeCheckValidity(candidate, [], requirement)
                == errSecSuccess else {
            throw UpdateError.untrusted
        }
    }

    /// The running binary can't overwrite itself while it's executing, so
    /// the actual swap happens here, after Encore has fully quit.
    private static func helperScript() -> String {
        """
        #!/bin/bash
        set -eu
        new_app="$1"
        target="$2"
        work="$3"
        incoming="${target}.incoming-$$"
        previous="${target}.previous-$$"
        for i in $(seq 1 50); do
        pgrep -x "\(appName)" >/dev/null || break
        sleep 0.2
        done
        rm -rf "$incoming"
        /usr/bin/ditto "$new_app" "$incoming"
        if [ -e "$target" ]; then mv "$target" "$previous"; fi
        if mv "$incoming" "$target"; then
        rm -rf "$previous"
        open "$target"
        rm -rf "$work"
        else
        if [ -e "$previous" ]; then mv "$previous" "$target"; fi
        exit 1
        fi
        """
    }

    private static func run(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError.toolFailed }
    }
}

/// Sits at the top of the window; only appears once a check finds
/// something newer, and never more than once per launch.
struct UpdateBanner: View {
    @ObservedObject var updater = Updater.shared

    var body: some View {
        if let available = updater.available {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("A new version (\(available.version)) is available.")
                        .font(.system(size: 11))
                    if updater.updateFailed {
                        Text("Couldn't update — try again later.")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if updater.updating {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Later") { updater.dismiss() }
                        .font(.system(size: 11))
                    Button("Update") { updater.performUpdate() }
                        .font(.system(size: 11))
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(
                cornerRadius: 8, style: .continuous))
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
