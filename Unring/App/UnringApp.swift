import AppKit
import SwiftUI

@main
struct UnringApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView()
                .environmentObject(appState)
        } label: {
            Image(nsImage: MenuBarIconRenderer.makeIcon(active: appState.notchEnabled))
        }
        .menuBarExtraStyle(.window)
    }
}

/// Manages the Settings/Dashboard `NSWindow` on demand and tears down `NSHostingController`
/// completely on close so SwiftUI & Metal backing textures are freed when running in the menu bar.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private var window: NSWindow?
    private weak var boundAppState: AppState?

    func open(appState: AppState) {
        boundAppState = appState
        NSApp.setActivationPolicy(.regular)

        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = SettingsWindowView().environmentObject(appState)
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(contentViewController: hosting)
        win.title = "Unring"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.center()
        win.delegate = self

        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        boundAppState?.spectrumModel.stop()
        window?.contentViewController = nil
        window?.delegate = nil
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }
}

/// Renders a crisp 18×18pt macOS template menu bar icon matching the carved-notch App Icon.
enum MenuBarIconRenderer {
    private static let activeIcon: NSImage = render(active: true)
    private static let bypassedIcon: NSImage = render(active: false)

    static func makeIcon(active: Bool) -> NSImage {
        active ? activeIcon : bypassedIcon
    }

    private static func render(active: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let heights: [CGFloat] = active
                ? [0.28, 0.56, 0.78, 0.14, 0.78, 0.56, 0.28]
                : [0.24, 0.42, 0.56, 0.56, 0.56, 0.42, 0.24]

            let barWidth: CGFloat = 1.65
            let spacing: CGFloat = 2.45
            let totalW = CGFloat(heights.count - 1) * spacing
            let startX = rect.midX - totalW * 0.5
            let maxH: CGFloat = 13.5

            for (i, hNorm) in heights.enumerated() {
                let x = startX + CGFloat(i) * spacing
                let h = max(barWidth, maxH * hNorm)
                let barRect = NSRect(
                    x: x - barWidth * 0.5,
                    y: rect.midY - h * 0.5,
                    width: barWidth,
                    height: h
                )
                let path = NSBezierPath(
                    roundedRect: barRect,
                    xRadius: barWidth * 0.5,
                    yRadius: barWidth * 0.5
                )
                let alpha: CGFloat = active ? (i == 3 ? 0.55 : 1.0) : 0.42
                NSColor.black.withAlphaComponent(alpha).setFill()
                path.fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
