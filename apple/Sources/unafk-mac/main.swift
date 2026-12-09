import AppKit
import SwiftUI
import UnafkKit

/// The release this build belongs to, from the app bundle; "dev" when the
/// binary runs outside one.
let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = AppModel()
    var window: NSWindow!

    func applicationDidFinishLaunching(_ n: Notification) {
        model.stopAssistant() // a link file left by a copy that was killed must not look like access
        let menu = NSMenu()
        let appItem = NSMenuItem()
        menu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit unafk", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let editItem = NSMenuItem()
        menu.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        NSApp.mainMenu = menu

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 760),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "unafk"
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(red: 0x0E / 255, green: 0x0F / 255, blue: 0x11 / 255, alpha: 1)
        window.minSize = NSSize(width: 940, height: 600)
        window.contentView = NSHostingView(rootView: ContentView(m: model))
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("unafk-main")
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        // While the picture has the keyboard, every key goes to the other
        // computer, ⌘ shortcuts included. System shortcuts such as ⌘Tab never
        // reach an app and stay with this Mac.
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] e in
            guard let v = self?.model.video, v.takesKeys else { return e }
            v.key(e)
            return nil
        }
    }

    func windowDidEnterFullScreen(_ n: Notification) { model.fullScreen = true }
    func windowDidExitFullScreen(_ n: Notification) { model.fullScreen = false }
    func windowDidResignKey(_ n: Notification) { model.video.releaseKeys() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ n: Notification) {
        model.stopAssistant()
        model.disconnect()
    }
}

// Launch Services adds arguments of its own (-psn…, -NS…); only a plain word
// is a command.
let args = Array(CommandLine.arguments.dropFirst())
if let first = args.first, !first.hasPrefix("-") || first == "-h" || first == "--help" {
    if first.hasPrefix("-") { print(Bench.usage + "\n\n" + Drive.usage); exit(0) }
    Bench.run(args)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
