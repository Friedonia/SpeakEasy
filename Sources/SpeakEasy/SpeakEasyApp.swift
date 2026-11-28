import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

final class FloatingWidgetWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        var constrained = super.constrainFrameRect(frameRect, to: screen)
        // Allow the small outer shadow padding to tuck right up against the menu bar
        if let visibleTop = (screen ?? self.screen ?? NSScreen.main)?.visibleFrame.maxY {
            let allowPad: CGFloat = 7
            if frameRect.maxY > visibleTop && frameRect.maxY <= visibleTop + allowPad {
                constrained.origin.y = frameRect.origin.y
            }
        }
        return constrained
    }
}

private final class FilePromiseDropBox: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        urls.append(url)
        lock.unlock()
    }

    func snapshot() -> [URL] {
        lock.lock()
        let copy = urls
        lock.unlock()
        return copy
    }
}

private enum FilePromiseDropHelper {
    nonisolated static func receive(
        promises: [NSFilePromiseReceiver],
        dropDir: URL,
        controller: AppController
    ) {
        let group = DispatchGroup()
        let box = FilePromiseDropBox()
        let queue = OperationQueue()

        for promise in promises {
            group.enter()
            promise.receivePromisedFiles(atDestination: dropDir, options: [:], operationQueue: queue) { fileURL, error in
                defer { group.leave() }
                if error == nil {
                    box.append(fileURL)
                }
            }
        }

        group.notify(queue: .main) {
            let urls = box.snapshot()
            Task { @MainActor in
                if urls.count == 1,
                   let first = urls.first,
                   ClipboardManager.isImageFile(first),
                   let img = NSImage(contentsOf: first) {
                    controller.stageDroppedImage(img, displayName: first.lastPathComponent)
                    try? FileManager.default.removeItem(at: dropDir)
                } else if !urls.isEmpty {
                    controller.handleDroppedFiles(urls)
                }
            }
        }
    }
}

final class DroppableHostingView<Content: View>: NSHostingView<Content> {
    private let controller: AppController

    init(rootView: Content, controller: AppController) {
        self.controller = controller
        super.init(rootView: rootView)
        var types: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff, .URL, .string]
        types.append(contentsOf: NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        registerForDraggedTypes(types)
    }

    @available(*, unavailable)
    required init(rootView: Content) {
        fatalError("init(rootView:) has not been implemented")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        controller.isDropTargeted = true
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !controller.isDropTargeted {
            controller.isDropTargeted = true
        }
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        controller.isDropTargeted = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        controller.isDropTargeted = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        controller.isDropTargeted = false
        let pb = sender.draggingPasteboard

        // 1. Handle macOS File Promises (Screenshot floating thumbnail, Photos.app, Safari)
        if let promises = pb.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver],
           !promises.isEmpty {
            let dropDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("SpeakEasyDrops-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dropDir, withIntermediateDirectories: true)
            FilePromiseDropHelper.receive(promises: promises, dropDir: dropDir, controller: controller)
            return true
        }

        // 2. Handle local file URLs (Finder / Desktop)
        if let urls = pb.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty {
            controller.handleDroppedFiles(urls)
            return true
        }

        // 3. Handle direct image objects or raw PNG/TIFF data
        if let images = pb.readObjects(forClasses: [NSImage.self]) as? [NSImage],
           !images.isEmpty {
            controller.stageDroppedImages(images)
            return true
        }

        if let pngData = pb.data(forType: .png), let img = NSImage(data: pngData) {
            controller.stageDroppedImage(img)
            return true
        }

        if let tiffData = pb.data(forType: .tiff), let img = NSImage(data: tiffData) {
            controller.stageDroppedImage(img)
            return true
        }

        // 4. Handle dropped plain text
        if let text = pb.string(forType: .string) {
            controller.stageDroppedText(text)
            return true
        }

        return false
    }

    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        let cardRect = bounds.insetBy(dx: 7, dy: 7)
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 26, yRadius: 26)
        guard cardPath.contains(localPoint) else {
            return nil
        }
        return super.hitTest(point)
    }

    @objc func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty {
            controller.stageDroppedOrPickedFiles(urls)
            return
        }
        if let images = pb.readObjects(forClasses: [NSImage.self]) as? [NSImage], !images.isEmpty {
            controller.stageDroppedImages(images)
            return
        }
        if let pngData = pb.data(forType: .png), let img = NSImage(data: pngData) {
            controller.stageDroppedImage(img)
            return
        }
        if let tiffData = pb.data(forType: .tiff), let img = NSImage(data: tiffData) {
            controller.stageDroppedImage(img)
            return
        }
        if let text = pb.string(forType: .string) {
            controller.stageDroppedText(text)
        }
    }
}

@main
@MainActor
final class SpeakEasyAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = SpeakEasyAppDelegate()
        app.delegate = delegate
        app.run()
    }

    private let controller = AppController()
    private var statusItem: NSStatusItem!
    private var widgetWindow: FloatingWidgetWindow!
    private var recordsWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var hotKeyManager: GlobalHotKeyManager?
    private var statusHoldWorkItem: DispatchWorkItem?
    private var statusHoldTriggered = false
    private var copyDotPulse = false
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }
        // Run purely in the top menu bar without a Dock app icon
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()
        setupStatusBarItem()
        setupWidgetWindow()
        bindControllerUpdates()
        setupGlobalHotKeys()
    }

    private func setupGlobalHotKeys() {
        hotKeyManager = GlobalHotKeyManager(
            onToggleRecording: { [weak self] in
                self?.controller.toggleRecording()
            },
            onCopyPayload: { [weak self] in
                self?.controller.copyCurrentPayload()
            }
        )
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWidgetWindow()
        return true
    }

    // MARK: - Permanent Top-Right Menu Bar Icon (next to Bluetooth / Wi-Fi)

    private func setupStatusBarItem() {
        let posKey = "NSStatusItem Preferred Position SpeakEasyStatusItem"
        if UserDefaults.standard.object(forKey: posKey) == nil {
            // Place cleanly on the right side near Wi-Fi / Control Center
            UserDefaults.standard.set(150.0, forKey: posKey)
        }
        statusItem = NSStatusBar.system.statusItem(withLength: 26)
        statusItem.autosaveName = "SpeakEasyStatusItem"
        statusItem.isVisible = true
        updateStatusBarIcon(for: controller.phase)

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusBarClicked(_:))
            button.sendAction(on: [.leftMouseDown, .leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("SpeakEasy")
            button.toolTip = "SpeakEasy — Kurzer Klick: Widget · Langes Drücken / Rechtsklick: Records & Menü"
        }
    }

    @objc private func statusBarClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }

        if event.type == .rightMouseUp
            || event.modifierFlags.contains(.control)
            || event.modifierFlags.contains(.option) {
            statusHoldWorkItem?.cancel()
            statusHoldWorkItem = nil
            statusHoldTriggered = false
            showStatusContextMenu()
            return
        }

        if event.type == .leftMouseDown {
            statusHoldWorkItem?.cancel()
            statusHoldTriggered = false
            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.statusHoldTriggered = true
                self.showStatusContextMenu()
            }
            statusHoldWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: workItem)
            return
        }

        if event.type == .leftMouseUp {
            statusHoldWorkItem?.cancel()
            statusHoldWorkItem = nil
            if statusHoldTriggered {
                statusHoldTriggered = false
                return
            }
            if widgetWindow.isVisible {
                hideWidgetWindow()
            } else {
                showWidgetWindow()
            }
        }
    }

    private func showStatusContextMenu() {
        let menu = NSMenu()

        let widgetTitle = widgetWindow.isVisible ? "Widget ausblenden" : "Widget anzeigen"
        let toggleWidget = NSMenuItem(title: widgetTitle, action: #selector(toggleWidgetFromMenu), keyEquivalent: "")
        toggleWidget.target = self
        menu.addItem(toggleWidget)

        let recTitle = controller.phase == .recording ? "Aufnahme beenden" : "Aufnahme starten"
        let toggleRec = NSMenuItem(title: recTitle, action: #selector(toggleRecordingFromMenu), keyEquivalent: "i")
        toggleRec.keyEquivalentModifierMask = [.option, .command]
        toggleRec.target = self
        toggleRec.isEnabled = controller.phase != .transcribing
        menu.addItem(toggleRec)

        let copyItem = NSMenuItem(title: "In Zwischenablage kopieren", action: #selector(copyPayloadFromMenu), keyEquivalent: "c")
        copyItem.keyEquivalentModifierMask = [.control, .command]
        copyItem.target = self
        menu.addItem(copyItem)

        let latestPhoto = NSMenuItem(
            title: "Neuestes Bild aus Pfad kopieren",
            action: #selector(copyLatestImageFromPathAction),
            keyEquivalent: ""
        )
        latestPhoto.target = self
        menu.addItem(latestPhoto)

        menu.addItem(.separator())

        // Direct Records quick access (always reachable even without top-left app menu bar)
        let openRecordsItem = NSMenuItem(title: "Records & Verlauf öffnen…", action: #selector(openRecordsWindow), keyEquivalent: "r")
        openRecordsItem.target = self
        menu.addItem(openRecordsItem)

        let openPeopleItem = NSMenuItem(title: "Personen-Kartei…", action: #selector(openPeopleTabAction), keyEquivalent: "")
        openPeopleItem.target = self
        menu.addItem(openPeopleItem)

        let openSessionsItem = NSMenuItem(title: "Meetings & Vorlesungen…", action: #selector(openSessionsTabAction), keyEquivalent: "")
        openSessionsItem.target = self
        menu.addItem(openSessionsItem)

        let openVocabItem = NSMenuItem(title: "Mein Wörterbuch (Jargon)…", action: #selector(openVocabularyTabAction), keyEquivalent: "")
        openVocabItem.target = self
        menu.addItem(openVocabItem)

        let openIdeasItem = NSMenuItem(title: "Ideen & Kategorien…", action: #selector(openIdeasTabAction), keyEquivalent: "I")
        openIdeasItem.keyEquivalentModifierMask = [.command, .shift]
        openIdeasItem.target = self
        menu.addItem(openIdeasItem)

        let voiceSearchItem = NSMenuItem(title: "Idee per Sprache suchen…", action: #selector(openVoiceIdeaSearchAction), keyEquivalent: "f")
        voiceSearchItem.keyEquivalentModifierMask = [.command, .option]
        voiceSearchItem.target = self
        menu.addItem(voiceSearchItem)

        let dailyItem = NSMenuItem(title: "Tagesberichte…", action: #selector(openDailyTabAction), keyEquivalent: "")
        dailyItem.target = self
        menu.addItem(dailyItem)

        let calendarItem = NSMenuItem(title: "Kalender-Erinnerungen…", action: #selector(openCalendarTabAction), keyEquivalent: "")
        calendarItem.target = self
        menu.addItem(calendarItem)

        let recordsSubmenuItem = NSMenuItem(title: "Weitere Records-Aktionen", action: nil, keyEquivalent: "")
        recordsSubmenuItem.submenu = buildRecordsMenu()
        menu.addItem(recordsSubmenuItem)

        menu.addItem(.separator())

        // Model submenu & memory control
        let modelMenuItem = NSMenuItem(title: "Gemma Modell (\(controller.settings.selectedModel))", action: nil, keyEquivalent: "")
        let modelSubmenu = NSMenu()
        let models = controller.availableModels.isEmpty ? [controller.settings.selectedModel] : controller.availableModels
        for m in models {
            let item = NSMenuItem(title: m, action: #selector(selectModelFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = m
            item.state = (m == controller.settings.selectedModel) ? .on : .off
            modelSubmenu.addItem(item)
        }
        modelMenuItem.submenu = modelSubmenu
        menu.addItem(modelMenuItem)

        let freeRamItem = NSMenuItem(title: "Gemma-RAM jetzt freigeben", action: #selector(unloadModelFromMemoryAction), keyEquivalent: "")
        freeRamItem.target = self
        menu.addItem(freeRamItem)

        let loginItem = NSMenuItem(
            title: "Bei Anmeldung starten",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = LoginItemManager.isEnabled() ? .on : .off
        menu.addItem(loginItem)

        let settingsItem = NSMenuItem(title: "Einstellungen…", action: #selector(openSettingsWindow), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "SpeakEasy beenden", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        menu.delegate = self
        if let button = statusItem.button {
            let yPos = button.isFlipped ? (button.bounds.maxY + 4) : -4
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: yPos), in: button)
            button.highlight(false)
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if statusItem?.menu === menu {
            statusItem.menu = nil
        }
    }

    private func updateStatusBarIcon(for phase: WidgetPhase) {
        guard let button = statusItem?.button else { return }
        let badgeImage = Self.makeStatusBadgeImage(phase: phase, copySuccessPulse: copyDotPulse)
        badgeImage.isTemplate = false
        button.image = badgeImage
        button.contentTintColor = nil
    }

    private static func makeStatusBadgeImage(phase: WidgetPhase, copySuccessPulse: Bool = false) -> NSImage {
        let size = NSSize(width: 22, height: 18)
        let img = NSImage(size: size, flipped: false) { rect in
            // Outer rounded orange squircle badge — unmistakable in both Light and Dark mode!
            let squircleRect = NSRect(x: 1.5, y: 1.0, width: 17.5, height: 16.0)
            let bgPath = NSBezierPath(roundedRect: squircleRect, xRadius: 4.8, yRadius: 4.8)

            let topOrange = NSColor(red: 245.0 / 255.0, green: 112.0 / 255.0, blue: 12.0 / 255.0, alpha: 1.0)
            let botOrange = NSColor(red: 214.0 / 255.0, green: 80.0 / 255.0, blue: 0.0 / 255.0, alpha: 1.0)
            NSGradient(starting: topOrange, ending: botOrange)?.draw(in: bgPath, angle: -90)

            NSColor.white.withAlphaComponent(0.38).setStroke()
            bgPath.lineWidth = 0.75
            bgPath.stroke()

            // Crisp white microphone glyph centered inside badge
            let micX = squircleRect.midX
            let micW: CGFloat = 4.2
            let micH: CGFloat = 6.2
            let capsuleRect = NSRect(x: micX - micW / 2, y: squircleRect.minY + 6.4, width: micW, height: micH)
            let capsule = NSBezierPath(roundedRect: capsuleRect, xRadius: micW / 2, yRadius: micW / 2)
            NSColor.white.setFill()
            capsule.fill()

            let cradle = NSBezierPath()
            cradle.lineWidth = 1.3
            cradle.lineCapStyle = .round
            cradle.move(to: NSPoint(x: micX - 3.8, y: squircleRect.minY + 8.6))
            cradle.curve(
                to: NSPoint(x: micX + 3.8, y: squircleRect.minY + 8.6),
                controlPoint1: NSPoint(x: micX - 3.8, y: squircleRect.minY + 4.2),
                controlPoint2: NSPoint(x: micX + 3.8, y: squircleRect.minY + 4.2)
            )
            cradle.move(to: NSPoint(x: micX, y: squircleRect.minY + 5.2))
            cradle.line(to: NSPoint(x: micX, y: squircleRect.minY + 3.0))
            cradle.move(to: NSPoint(x: micX - 2.3, y: squircleRect.minY + 3.0))
            cradle.line(to: NSPoint(x: micX + 2.3, y: squircleRect.minY + 3.0))
            NSColor.white.setStroke()
            cradle.stroke()

            // Phase indicator dot at top-right when active (warm amber-orange during transcribing)
            let dotColor: NSColor? = if copySuccessPulse {
                NSColor(red: 30.0 / 255.0, green: 210.0 / 255.0, blue: 40.0 / 255.0, alpha: 1.0)
            } else {
                switch phase {
                case .idle: nil
                case .recording: NSColor.systemRed
                case .transcribing: NSColor(red: 1.0, green: 0.78, blue: 0.14, alpha: 1.0)
                case .readyToCopy: NSColor(red: 30.0 / 255.0, green: 210.0 / 255.0, blue: 40.0 / 255.0, alpha: 1.0)
                }
            }
            if let dotColor {
                let dotRect = NSRect(x: 15.2, y: 11.8, width: 5.8, height: 5.8)
                let dotPath = NSBezierPath(ovalIn: dotRect)
                NSColor.white.setFill()
                NSBezierPath(ovalIn: dotRect.insetBy(dx: -0.9, dy: -0.9)).fill()
                dotColor.setFill()
                dotPath.fill()
            }
            return true
        }
        img.isTemplate = false
        return img
    }

    // MARK: - Top-Left Application Menu Bar (next to Apple logo) — includes Records!

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // 1. App Menu: SpeakEasy
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "SpeakEasy")
        appMenu.addItem(withTitle: "Über SpeakEasy", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Einstellungen…", action: #selector(openSettingsWindow), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)

        appMenu.addItem(.separator())

        let showWidgetItem = NSMenuItem(title: "Widget anzeigen", action: #selector(showWidgetMenuAction), keyEquivalent: "1")
        showWidgetItem.target = self
        appMenu.addItem(showWidgetItem)

        let hideWidgetItem = NSMenuItem(title: "Widget ausblenden", action: #selector(hideWidgetMenuAction), keyEquivalent: "w")
        hideWidgetItem.target = self
        appMenu.addItem(hideWidgetItem)

        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "SpeakEasy ausblenden", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "SpeakEasy beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // 2. Records Menu (shared between app menu bar and status bar submenu)
        let recordsMenuItem = NSMenuItem()
        recordsMenuItem.submenu = buildRecordsMenu()
        mainMenu.addItem(recordsMenuItem)

        // 3. Standard Edit Menu (so Cmd+C / Cmd+V / Cmd+A work cleanly in search/text views)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Bearbeiten")
        editMenu.addItem(withTitle: "Widerrufen", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Wiederholen", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Ausschneiden", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Kopieren", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Einsetzen", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Alles auswählen", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Floating Widget Window

    private func setupWidgetWindow() {
        let contentView = WidgetView(
            controller: controller,
            onClose: { [weak self] in self?.hideWidgetWindow() },
            onMinimize: { [weak self] in self?.minimizeWidgetWindow() }
        )

        let hostingView = DroppableHostingView(rootView: contentView, controller: controller)
        let fittingSize = hostingView.fittingSize

        let window = FloatingWidgetWindow(
            contentRect: NSRect(origin: .zero, size: fittingSize),
            styleMask: [.borderless, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self

        let oldOrigin = window.frame.origin
        if !window.setFrameAutosaveName("SpeakEasyWidgetFrame") {
            positionWidgetBelowStatusBar(window, size: fittingSize)
        } else {
            let prevTop = window.frame.maxY
            window.setContentSize(fittingSize)
            window.setFrameOrigin(NSPoint(x: oldOrigin.x == 0 ? window.frame.origin.x : window.frame.origin.x, y: prevTop - fittingSize.height))
            ensureWidgetWindowOnScreen(window)
        }
        window.setContentSize(fittingSize)
        window.makeFirstResponder(hostingView)

        widgetWindow = window
    }

    private func buildRecordsMenu() -> NSMenu {
        let recordsMenu = NSMenu(title: "Records")

        let openRecordsItem = NSMenuItem(title: "Verlauf öffnen…", action: #selector(openRecordsWindow), keyEquivalent: "r")
        openRecordsItem.target = self
        recordsMenu.addItem(openRecordsItem)

        let openPeopleItem = NSMenuItem(title: "Personen-Kartei…", action: #selector(openPeopleTabAction), keyEquivalent: "p")
        openPeopleItem.keyEquivalentModifierMask = [.command, .option]
        openPeopleItem.target = self
        recordsMenu.addItem(openPeopleItem)

        let openSessionsItem = NSMenuItem(title: "Meetings & Vorlesungen…", action: #selector(openSessionsTabAction), keyEquivalent: "m")
        openSessionsItem.keyEquivalentModifierMask = [.command, .option]
        openSessionsItem.target = self
        recordsMenu.addItem(openSessionsItem)

        let openVocabItem = NSMenuItem(title: "Mein Wörterbuch (Jargon)…", action: #selector(openVocabularyTabAction), keyEquivalent: "w")
        openVocabItem.keyEquivalentModifierMask = [.command, .option]
        openVocabItem.target = self
        recordsMenu.addItem(openVocabItem)

        let openIdeasItem = NSMenuItem(title: "Ideen & Kategorien…", action: #selector(openIdeasTabAction), keyEquivalent: "I")
        openIdeasItem.keyEquivalentModifierMask = [.command, .shift]
        openIdeasItem.target = self
        recordsMenu.addItem(openIdeasItem)

        let voiceSearchItem = NSMenuItem(title: "Idee per Sprache suchen…", action: #selector(openVoiceIdeaSearchAction), keyEquivalent: "f")
        voiceSearchItem.keyEquivalentModifierMask = [.command, .option]
        voiceSearchItem.target = self
        recordsMenu.addItem(voiceSearchItem)

        let calendarItem = NSMenuItem(title: "Kalender-Erinnerungen…", action: #selector(openCalendarTabAction), keyEquivalent: "k")
        calendarItem.keyEquivalentModifierMask = [.command, .option]
        calendarItem.target = self
        recordsMenu.addItem(calendarItem)

        let dailyItem = NSMenuItem(title: "Tagesberichte…", action: #selector(openDailyTabAction), keyEquivalent: "t")
        dailyItem.keyEquivalentModifierMask = [.command, .option]
        dailyItem.target = self
        recordsMenu.addItem(dailyItem)

        recordsMenu.addItem(.separator())

        let rollupNowItem = NSMenuItem(title: "Heute jetzt zusammenfassen", action: #selector(rollupTodayAction), keyEquivalent: "")
        rollupNowItem.target = self
        recordsMenu.addItem(rollupNowItem)

        let importSessionItem = NSMenuItem(title: "iPhone-Audio / Meeting importieren…", action: #selector(importSessionAudioAction), keyEquivalent: "")
        importSessionItem.target = self
        recordsMenu.addItem(importSessionItem)

        let clearStageItem = NSMenuItem(title: "Abgelegte Fotos / Dateien leeren", action: #selector(clearStagedAttachmentsAction), keyEquivalent: "")
        clearStageItem.target = self
        recordsMenu.addItem(clearStageItem)

        let openTxtItem = NSMenuItem(title: "Heutige records.txt öffnen", action: #selector(openRecordsTextFile), keyEquivalent: "O")
        openTxtItem.keyEquivalentModifierMask = [.command, .shift]
        openTxtItem.target = self
        recordsMenu.addItem(openTxtItem)

        let revealIdeasItem = NSMenuItem(title: "Ideen-Ordner im Finder zeigen", action: #selector(revealIdeasFolder), keyEquivalent: "")
        revealIdeasItem.target = self
        recordsMenu.addItem(revealIdeasItem)

        let revealFolderItem = NSMenuItem(title: "Speicherordner im Finder zeigen", action: #selector(revealRecordsFolder), keyEquivalent: "")
        revealFolderItem.target = self
        recordsMenu.addItem(revealFolderItem)

        return recordsMenu
    }

    private func positionWidgetBelowStatusBar(_ window: NSWindow, size: NSSize? = nil) {
        let targetSize = size ?? window.frame.size
        let buttonWindow = statusItem?.button?.window
        let targetScreen = buttonWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = targetScreen?.visibleFrame else {
            window.center()
            return
        }

        let desiredX: CGFloat
        if let btnFrame = buttonWindow?.frame {
            desiredX = min(visible.maxX - targetSize.width - 8, max(visible.minX + 8, btnFrame.midX - targetSize.width / 2))
        } else {
            desiredX = visible.maxX - targetSize.width - 24
        }
        let desiredY = visible.maxY - targetSize.height - 4
        window.setFrameOrigin(NSPoint(x: desiredX, y: desiredY))
    }

    private func ensureWidgetWindowOnScreen(_ window: NSWindow) {
        let frame = window.frame
        let onAnyScreen = NSScreen.screens.contains { screen in
            let intersection = frame.intersection(screen.visibleFrame)
            return intersection.width >= 40 && intersection.height >= 40
        }
        if !onAnyScreen {
            positionWidgetBelowStatusBar(window)
        }
    }

    private func bindControllerUpdates() {
        controller.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] newPhase in
                self?.updateStatusBarIcon(for: newPhase)
            }
            .store(in: &cancellables)

        controller.$copyFlashCounter
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.copyDotPulse = true
                self.updateStatusBarIcon(for: self.controller.phase)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
                    guard let self else { return }
                    self.copyDotPulse = false
                    self.updateStatusBarIcon(for: self.controller.phase)
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Window Visibility & Activation Policy (Pure Menu Bar App — No Dock Icon)

    private func activateMenuBarApp() {
        if NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func showWidgetWindow() {
        activateMenuBarApp()
        ensureWidgetWindowOnScreen(widgetWindow)
        if widgetWindow.isMiniaturized {
            widgetWindow.deminiaturize(nil)
        }
        widgetWindow.makeKeyAndOrderFront(nil)
    }

    func hideWidgetWindow() {
        widgetWindow.orderOut(nil)
    }

    func minimizeWidgetWindow() {
        hideWidgetWindow()
    }

    func windowWillClose(_ notification: Notification) {
        if NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: - Menu Actions

    @objc private func toggleWidgetFromMenu() {
        if widgetWindow.isVisible {
            hideWidgetWindow()
        } else {
            showWidgetWindow()
        }
    }

    @objc private func showWidgetMenuAction() {
        showWidgetWindow()
    }

    @objc private func hideWidgetMenuAction() {
        if let keyWindow = NSApp.keyWindow, keyWindow !== widgetWindow {
            keyWindow.close()
        } else {
            hideWidgetWindow()
        }
    }

    @objc private func toggleRecordingFromMenu() {
        showWidgetWindow()
        controller.toggleRecording()
    }

    @objc private func copyPayloadFromMenu() {
        controller.copyCurrentPayload()
    }

    @objc private func copyLatestImageFromPathAction() {
        controller.copyLatestImageFromWatchPath()
    }

    @objc private func selectModelFromMenu(_ sender: NSMenuItem) {
        if let model = sender.representedObject as? String {
            controller.settings.selectedModel = model
        }
    }

    @objc private func toggleLaunchAtLogin() {
        LoginItemManager.setEnabled(!LoginItemManager.isEnabled())
    }

    @objc private func unloadModelFromMemoryAction() {
        Task {
            await controller.unloadModelFromMemoryNow()
        }
    }

    @objc private func openRecordsWindow() {
        openRecordsSection(.verlauf)
    }

    @objc private func openPeopleTabAction() {
        openRecordsSection(.personen)
    }

    @objc private func openSessionsTabAction() {
        openRecordsSection(.vorlesungen)
    }

    @objc private func openVocabularyTabAction() {
        openRecordsSection(.woerterbuch)
    }

    @objc private func openIdeasTabAction() {
        openRecordsSection(.ideen)
    }

    @objc private func openVoiceIdeaSearchAction() {
        openRecordsSection(.ideen)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.controller.toggleVoiceIdeaSearch()
        }
    }

    @objc private func openCalendarTabAction() {
        openRecordsSection(.kalender)
    }

    @objc private func openDailyTabAction() {
        openRecordsSection(.tagesberichte)
    }

    @objc private func rollupTodayAction() {
        openRecordsSection(.tagesberichte)
        Task {
            await controller.rollupDay()
        }
    }

    @objc private func clearStagedAttachmentsAction() {
        controller.clearStagedAttachments()
    }

    @objc private func importSessionAudioAction() {
        openRecordsSection(.verlauf)
        let panel = NSOpenPanel()
        panel.title = "iPhone Meeting-/Vorlesungs-Audio (.m4a/.wav) oder Protokoll (.txt/.md) importieren"
        panel.prompt = "Mit Gemma auswerten"
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.audio, .mpeg4Audio, .wav, .mp3, .plainText]
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                await controller.importSessionFileAndProcess(url)
            }
        }
    }

    private func openRecordsSection(_ tab: RecordsSectionTab) {
        controller.selectedRecordsTab = tab
        activateMenuBarApp()
        if recordsWindow == nil {
            let view = RecordsWindowView(
                controller: controller,
                store: controller.recordsStore,
                calendarManager: controller.calendarManager
            )
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "SpeakEasy — Records"
            window.contentView = NSHostingView(rootView: view)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            recordsWindow = window
        }
        recordsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func openSettingsWindow() {
        activateMenuBarApp()
        if settingsWindow == nil {
            let view = SettingsView(controller: controller, settings: controller.settings)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 500, height: 440),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.title = "SpeakEasy Einstellungen"
            window.contentView = NSHostingView(rootView: view)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func openRecordsTextFile() {
        NSWorkspace.shared.open(controller.recordsStore.textFileURL)
    }

    @objc private func revealIdeasFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([controller.recordsStore.ideasDirectoryURL])
    }

    @objc private func revealRecordsFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([controller.recordsStore.textFileURL])
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
