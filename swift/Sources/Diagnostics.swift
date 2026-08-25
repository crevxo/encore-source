import AppKit
import SwiftUI

/// `Encore --dump-layout --tab N` builds the interface in an offscreen
/// host view and prints every control it finds, so the layout can be
/// checked without putting anything on screen.
@MainActor
enum Diagnostics {
    static func run() {
        let size = NSSize(width: 600, height: 900)
        let state = AppState()
        let host = NSHostingView(rootView: RootView(state: state))
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        // A second pass: SwiftUI settles sizes after the first layout.
        host.layoutSubtreeIfNeeded()
        print("host size: \(host.fittingSize)  (window content \(size))")
        dump(host, depth: 0)
        NSApp.terminate(nil)
    }

    /// Prints only the controls and text a person would actually see.
    private static func dump(_ view: NSView, depth: Int) {
        var detail = ""
        if let button = view as? NSButton {
            detail = "button “\(button.title)”"
        } else if let popup = view as? NSPopUpButton {
            detail = "menu “\(popup.titleOfSelectedItem ?? "")”"
        } else if let slider = view as? NSSlider {
            detail = "slider"
            _ = slider
        } else if view is NSSegmentedControl {
            detail = "segmented"
        } else if let field = view as? NSTextField {
            detail = field.isEditable
                ? "field “\(field.stringValue)”"
                : "text  “\(field.stringValue)”"
        } else if view is NSTableView {
            detail = "list"
        }

        if !detail.isEmpty {
            let origin = view.convert(NSPoint.zero, to: nil)
            print(String(format: "  x=%5.0f y=%5.0f  w=%5.0f h=%4.0f  %@",
                         origin.x, origin.y, view.frame.width,
                         view.frame.height, detail))
        }
        for sub in view.subviews { dump(sub, depth: depth + 1) }
    }
}

/// When set by `--tab N`, the window shows that one tab on its own so the
/// layout dump can inspect it.
let diagnosticTab: Int? = {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: "--tab"), i + 1 < args.count else {
        return nil
    }
    return Int(args[i + 1])
}()
