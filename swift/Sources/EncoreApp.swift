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
        // Sending keystrokes and watching for hotkeys both need Accessibility.
        // Only raise the system prompt when it is actually missing — asking
        // on every launch when permission is already granted is just noise.
        if !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue()
                           as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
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
