import AppKit

@main
@MainActor
final class Application: NSObject, NSApplicationDelegate {
    private var window: Studio?
    private var about: AboutPanel?
    @objc func showAbout() {
        if about == nil { about = AboutPanel() }
        about?.makeKeyAndOrderFront(nil)
    }

    private var pending: URL?
    #if (IVGOBO_SPARKLE_LAB && IVGOBO_UPDATE_LAB) || IVGOBO_SPARKLE
    private var updates: AppUpdates?
    #endif

    static func main() {
        useEnglish()
        let app = NSApplication.shared
        let delegate = Application()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let root = Bundle.main.bundleURL
        let studio = Studio(engine: root.appendingPathComponent("Contents/Helpers/ivgobo"))
        window = studio
        let menu = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle:"About IVGobo", action:#selector(showAbout), keyEquivalent:"").target = self
        app.addItem(withTitle:"Video Editor", action:#selector(Studio.showVideoEditor), keyEquivalent:"").target = studio
        app.addItem(.separator())
        app.addItem(withTitle: "Quit IVGobo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let mainItem = NSMenuItem()
        menu.addItem(mainItem)
        mainItem.submenu = app
        let files = NSMenu(title: "File")
        func shortcutOnly(_ item:NSMenuItem) {
            item.allowsKeyEquivalentWhenHidden = true
            item.isHidden = true
        }
        func item(_ title: String, _ selector: Selector, _ key: String, shift: Bool = false, hidden: Bool = false) {
            let item = files.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.target = studio
            if hidden { shortcutOnly(item) }
            if shift { item.keyEquivalentModifierMask = [.command, .shift] }
        }
        item("New Project…", #selector(Studio.newProject), "n")
        item("Open…", #selector(Studio.openFile), "o")
        item("Inspect 3D Model…", #selector(Studio.chooseModel), "i", hidden:true)
        item("Close Project", #selector(Studio.closeProject), "w", shift: true)
        files.addItem(.separator())
        item("Save", #selector(Studio.save), "s")
        item("Save As…", #selector(Studio.saveAs), "s", shift: true)
        let settings = files.addItem(withTitle:"Export Settings…",action:#selector(Studio.exportSettings),keyEquivalent:"e")
        settings.target = studio
        settings.keyEquivalentModifierMask = [.command,.option]
        shortcutOnly(settings)
        item("Export or Stop", #selector(Studio.renderOrStop), "e", hidden:true)
        files.addItem(.separator())
        files.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let fileItem = NSMenuItem()
        menu.addItem(fileItem)
        fileItem.submenu = files
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        menu.addItem(editItem)
        editItem.submenu = edit
        let view = NSMenu(title: "View")
        let toggle = view.addItem(withTitle: "Toggle Project Chat", action: #selector(Studio.toggleChat), keyEquivalent: "s")
        toggle.keyEquivalentModifierMask = [.command, .option]
        toggle.target = studio
        let follow = view.addItem(withTitle:"Follow Output", action:#selector(Studio.toggleFollow(_:)), keyEquivalent:"l")
        follow.keyEquivalentModifierMask = [.command,.control]
        shortcutOnly(follow)
        follow.target = studio
        follow.state = studio.monitor.follow ? .on : .off
        view.addItem(withTitle:"Latest Video", action:#selector(Studio.latestVideo), keyEquivalent:"").target = studio
        let viewItem = NSMenuItem()
        menu.addItem(viewItem)
        viewItem.submenu = view
        NSApp.mainMenu = menu
        studio.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        #if (IVGOBO_SPARKLE_LAB && IVGOBO_UPDATE_LAB) || IVGOBO_SPARKLE
        do { updates = try AppUpdates(studio:studio,menu:app,explicit:pending) }
        catch {
            // A second GUI or uncertain installation must not open a writable session.
            FileHandle.standardError.write(Data(("Update state unavailable: " + String(describing:error) + "\n").utf8))
            #if IVGOBO_SPARKLE_LAB
            if CommandLine.arguments.contains(where:{ $0.hasPrefix("--ivgobo-local-") }) { Darwin.exit(75) }
            #endif
            do {
                let alert = NSAlert()
                alert.messageText = "IVGobo could not resume safely"
                alert.informativeText = error is DocumentError
                    ? "The saved project changed or is unavailable. Your files were left untouched. Open a project directly in Finder to continue."
                    : "Close any other copy and wait for the installer to finish before reopening IVGobo. If this persists, check the installation."
                alert.addButton(withTitle:"Quit")
                alert.runModal()
            }
            Darwin.exit(75)
        }
        #else
        if let url = pending { studio.open(url) }
        #endif
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        #if (IVGOBO_SPARKLE_LAB && IVGOBO_UPDATE_LAB) || IVGOBO_SPARKLE
        guard updates?.locked != true else { return }
        #endif
        guard let url = urls.first else { return }
        if let window { window.open(url) } else { pending = url }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        #if (IVGOBO_SPARKLE_LAB && IVGOBO_UPDATE_LAB) || IVGOBO_SPARKLE
        #if IVGOBO_SPARKLE_LAB
        if updates?.pauseForFailureTest() == true { return .terminateLater }
        #endif
        if updates?.preventExit == true { return .terminateCancel }
        #endif
        return window?.prepareToClose() == false ? .terminateCancel : .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
