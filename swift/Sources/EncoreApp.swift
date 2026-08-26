import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ note: Notification) {
        let headless = CommandLine.arguments.contains("--dump-layout")
            || CommandLine.arguments.contains("--self-test")
            || CommandLine.arguments.contains("--emit-probe")
            || CommandLine.arguments.contains("--verify-gate")
            || CommandLine.arguments.contains("--report-permissions")
        NSApp.setActivationPolicy(headless ? .accessory : .regular)
        if CommandLine.arguments.contains("--dump-layout") {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { Diagnostics.run() }
            }
            return
        }
        // An earlier build saved a much larger window frame; drop any
        // stored frame so the window opens at its designed size.
        for key in UserDefaults.standard.dictionaryRepresentation().keys
        where key.hasPrefix("NSWindow Frame") {
            UserDefaults.standard.removeObject(forKey: key)
        }
        if let index = CommandLine.arguments.firstIndex(of: "--export-preview"),
           index + 1 < CommandLine.arguments.count {
            IconArt.exportPreview(to: CommandLine.arguments[index + 1])
            exit(0)
        }
        if let index = CommandLine.arguments.firstIndex(of: "--export-icons"),
           index + 1 < CommandLine.arguments.count {
            IconArt.exportIconset(to: CommandLine.arguments[index + 1])
            exit(0)
        }
        if let index = CommandLine.arguments.firstIndex(
                of: "--report-permissions"),
           index + 1 < CommandLine.arguments.count {
            let path = CommandLine.arguments[index + 1]
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    SelfTest.reportPermissions(to: path)
                }
            }
            return
        }
        if CommandLine.arguments.contains("--verify-gate") {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { SelfTest.verifyGate() }
            }
            return
        }
        if CommandLine.arguments.contains("--emit-probe") {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { SelfTest.emitProbe() }
            }
            return
        }
        if CommandLine.arguments.contains("--self-test") {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { SelfTest.run() }
            }
            return
        }
        if CommandLine.arguments.contains("--print-window-size") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                for w in NSApp.windows where w.isVisible {
                    print("window content:",
                          w.contentView?.frame.size ?? .zero,
                          " frame:", w.frame.size)
                }
                NSApp.terminate(nil)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        // Deliberately not requesting Accessibility here. Doing it
        // automatically on every launch means the system's own permission
        // dialog can appear with no action of the user's behind it — and
        // since it doesn't track live TCC state, it can sit open across
        // several relaunches looking stuck even after granting elsewhere.
        // PermissionGate's "Allow…" button is the one place that asks,
        // so the dialog only ever shows up because of something the user
        // just clicked.
        Updater.shared.checkOnLaunch()
    }

    func applicationShouldTerminateAfterLastWindowClosed(
        _ sender: NSApplication) -> Bool { true }
}

@main
struct EncoreApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup("Encore") {
            RootView(state: state)
                .preferredColorScheme(.dark)
                .onReceive(NotificationCenter.default.publisher(
                    for: NSApplication.willTerminateNotification)) { _ in
                    state.saveNow()
                }
        }
        .defaultSize(width: 600, height: 420)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .help) {}
        }
    }
}
