import AppKit
import Combine
import SwiftUI

final class DragSurface: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}

final class ResizeSurface: NSView {
    struct Edges: OptionSet {
        let rawValue: Int
        static let left = Self(rawValue: 1)
        static let right = Self(rawValue: 2)
        static let bottom = Self(rawValue: 4)
        static let top = Self(rawValue: 8)
    }

    var resize: ((NSRect) -> Void)?
    private let edgeWidth: CGFloat = 8
    private let cornerWidth: CGFloat = 24
    private var startingPoint = NSPoint.zero
    private var startingFrame = NSRect.zero
    private var activeEdges: Edges = []

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func edges(at point: NSPoint) -> Edges {
        let left = point.x - bounds.minX
        let right = bounds.maxX - point.x
        let bottom = point.y - bounds.minY
        let top = bounds.maxY - point.y
        let horizontalCorner = min(left, right) < cornerWidth
        let verticalCorner = min(bottom, top) < cornerWidth
        if horizontalCorner && verticalCorner {
            return [left < right ? .left : .right, bottom < top ? .bottom : .top]
        }
        var edges: Edges = []
        if left < edgeWidth { edges.insert(.left) }
        else if right < edgeWidth { edges.insert(.right) }
        if bottom < edgeWidth { edges.insert(.bottom) }
        else if top < edgeWidth { edges.insert(.top) }
        return edges
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, bounds.contains(point), !edges(at: point).isEmpty else { return nil }
        return self
    }

    override func resetCursorRects() {
        let w = bounds.width, h = bounds.height
        for x in [0, w - edgeWidth] {
            addCursorRect(NSRect(x: x, y: cornerWidth, width: edgeWidth, height: h - 2 * cornerWidth),
                          cursor: .columnResize)
        }
        for y in [0, h - edgeWidth] {
            addCursorRect(NSRect(x: cornerWidth, y: y, width: w - 2 * cornerWidth, height: edgeWidth),
                          cursor: .rowResize)
        }
        for x in [0, w - cornerWidth] {
            for y in [0, h - cornerWidth] {
                let direction: NSCursor.FrameResizePosition = (x == 0, y == 0) == (true, true) ? .bottomLeft
                    : x == 0 ? .topLeft : y == 0 ? .bottomRight : .topRight
                addCursorRect(NSRect(x: x, y: y, width: cornerWidth, height: cornerWidth),
                              cursor: .frameResize(position: direction, directions: .all))
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        activeEdges = edges(at: convert(event.locationInWindow, from: nil))
        startingPoint = NSEvent.mouseLocation
        startingFrame = window.frame
    }

    override func mouseDragged(with event: NSEvent) {
        guard !activeEdges.isEmpty else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - startingPoint.x
        let dy = current.y - startingPoint.y
        var size = startingFrame.size
        if activeEdges.contains(.left) { size.width -= dx }
        if activeEdges.contains(.right) { size.width += dx }
        if activeEdges.contains(.bottom) { size.height -= dy }
        if activeEdges.contains(.top) { size.height += dy }

        var limits = TileSettings()
        limits.setSize(size)
        var frame = startingFrame
        frame.size = limits.size
        if activeEdges.contains(.left) { frame.origin.x = startingFrame.maxX - frame.width }
        if activeEdges.contains(.bottom) { frame.origin.y = startingFrame.maxY - frame.height }
        resize?(frame)
    }

    override func mouseUp(with event: NSEvent) { activeEdges = [] }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let siteStore: SiteStore
    private let model: VisitsModel
    private let preferences = TilePreferences()

    override init() {
        let store = SiteStore()
        self.siteStore = store
        self.model = VisitsModel(siteStore: store)
        super.init()
    }
    private let placementKey = "WebsiteVisitsTileFrame"
    private let desktopLevel = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
    private var tile: NSPanel!
    private var tileBase: NSVisualEffectView!
    private var dragSurface: DragSurface!
    private var resizeSurface: ResizeSurface!
    private var statusItem: NSStatusItem?
    // RFO2: Left-click opens the interactive Command Center popover; right-click opens the quick menu.
    private var statusMenu: NSMenu?
    private var statusPopover: NSPopover?
    private var hideDockIconItem: NSMenuItem!
    private var floatItem: NSMenuItem!
    private var moveItem: NSMenuItem!
    private var lockItem: NSMenuItem!
    private var resetItem: NSMenuItem!
    private var settingsWindow: NSWindow?
    private var settingsObserver: AnyCancellable?
    private var snapshotObserver: AnyCancellable?
    private var moving = false
    private var requestedResizeFrame: NSRect?

    func configureActivationPolicy() {
        applyActivationPolicy(hideDockIcon: preferences.settings.hideDockIcon)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let url = Bundle.main.url(forResource: "WebTickr", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        let bounds = NSRect(origin: .zero, size: preferences.settings.size)
        tile = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                       backing: .buffered, defer: false)
        tile.title = "WebTickr"
        tile.backgroundColor = .clear
        tile.isOpaque = false
        tile.hasShadow = true
        tile.hidesOnDeactivate = false
        tile.isReleasedWhenClosed = false
        tile.animationBehavior = .none
        tile.delegate = self
        tile.level = desktopLevel
        tile.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        tileBase = NSVisualEffectView(frame: bounds)
        tileBase.blendingMode = .behindWindow
        tileBase.material = .menu
        tileBase.state = .active
        tileBase.wantsLayer = true
        tileBase.layer?.cornerRadius = 25
        tileBase.layer?.cornerCurve = .continuous
        tileBase.layer?.masksToBounds = true
        let hosting = NSHostingView(rootView: DesktopTileView(model: model, siteStore: siteStore, preferences: preferences))
        hosting.frame = bounds
        hosting.autoresizingMask = [.width, .height]
        tileBase.addSubview(hosting)
        dragSurface = DragSurface()
        tileBase.addSubview(dragSurface)
        resizeSurface = ResizeSurface()
        resizeSurface.resize = { [weak self] frame in
            guard let self, !preferences.settings.resizingLocked, tile.frame.size != frame.size else { return }
            requestedResizeFrame = frame
            preferences.settings.setSize(frame.size)
            requestedResizeFrame = nil
        }
        tileBase.addSubview(resizeSurface)
        tile.contentView = tileBase

        installApplicationMenu()
        installMenu()
        restorePlacement()
        apply(preferences.settings)
        settingsObserver = preferences.$settings.dropFirst().sink { [weak self] settings in
            self?.apply(settings)
        }
        snapshotObserver = model.$snapshot.sink { [weak self] _ in
            self?.updateStatusBarBadge()
        }
        tile.orderFrontRegardless()
        model.start(refreshIntervalSeconds: preferences.settings.refreshIntervalSeconds)
        // Quiet native widget launch: only open Settings automatically if no sites or tokens are connected yet
        let hasAnyToken = Analytics.hasCloudflareToken() || Analytics.hasGoogleToken()
        if siteStore.enabledSites.isEmpty || !hasAnyToken {
            showSettings()
        }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) { restorePlacement() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func windowDidMove(_ notification: Notification) {
        guard notification.object as? NSWindow === tile,
              let screen = tile.screen, screen.visibleFrame.contains(tile.frame) else { return }
        savePlacement()
    }

    private func installApplicationMenu() {
        let bar = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "WebTickr")
        let about = appMenu.addItem(withTitle: "About WebTickr", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        about.target = NSApp
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide WebTickr", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h").target = NSApp
        appMenu.addItem(withTitle: "Quit WebTickr", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        appItem.submenu = appMenu
        bar.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        bar.addItem(editItem)

        let viewItem = NSMenuItem()
        let view = NSMenu(title: "View")
        view.addItem(withTitle: "Refresh Counts", action: #selector(refresh), keyEquivalent: "r").target = self
        view.addItem(withTitle: "Open Cloudflare Analytics", action: #selector(openDashboard), keyEquivalent: "").target = self
        viewItem.submenu = view
        bar.addItem(viewItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowItem.submenu = window
        bar.addItem(windowItem)
        NSApp.mainMenu = bar
        NSApp.windowsMenu = window
    }

    private func installMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        let heartbeat = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "WebTickr")?
            .withSymbolConfiguration(symbolConfig)
        heartbeat?.isTemplate = true
        item.button?.image = heartbeat
        item.button?.toolTip = "WebTickr — Click for Dashboard, Right-Click for Menu"
        // RFO2: Handle left-click (popover dashboard) and right-click (classic NSMenu).
        item.button?.target = self
        item.button?.action = #selector(handleStatusItemClick(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        let menu = NSMenu()
        menu.addItem(withTitle: "Websites & Settings…", action: #selector(showSettings), keyEquivalent: ",")
        hideDockIconItem = menu.addItem(withTitle: "Hide Dock Icon", action: #selector(toggleDockIcon), keyEquivalent: "")
        floatItem = menu.addItem(withTitle: "Pin Tile Above Windows", action: #selector(toggleFloatAboveWindows), keyEquivalent: "")
        menu.addItem(withTitle: "Refresh Counts", action: #selector(refresh), keyEquivalent: "r")
        menu.addItem(.separator())
        moveItem = menu.addItem(withTitle: "Move or Resize…", action: #selector(toggleMoveMode), keyEquivalent: "")
        lockItem = menu.addItem(withTitle: "Lock Tile", action: #selector(toggleLock), keyEquivalent: "")
        resetItem = menu.addItem(withTitle: "Reset Position", action: #selector(resetPosition), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Cloudflare Token…", action: #selector(setToken), keyEquivalent: "")
        menu.addItem(withTitle: "Open Cloudflare Analytics", action: #selector(openDashboard), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit WebTickr", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for entry in menu.items.dropLast() where !entry.isSeparatorItem { entry.target = self }
        menu.autoenablesItems = false
        statusMenu = menu
        statusItem = item
    }

    // RFO2: Opens the Command Center popover on left-click or pops the utility menu on right-click.
    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            statusPopover?.performClose(nil)
            if let menu = statusMenu {
                statusItem?.menu = menu
                sender.performClick(nil)
                statusItem?.menu = nil
            }
            return
        }
        toggleStatusPopover(relativeTo: sender)
    }

    // RFO2: Lazily creates and toggles the interactive Menu Bar Command Center popover.
    private func toggleStatusPopover(relativeTo button: NSStatusBarButton) {
        if let popover = statusPopover, popover.isShown {
            popover.performClose(nil)
            return
        }
        if statusPopover == nil {
            let popover = NSPopover()
            popover.behavior = .transient
            popover.animates = true
            let root = MenuBarPopoverView(
                model: model,
                siteStore: siteStore,
                preferences: preferences,
                openSettings: { [weak self] in self?.showSettings() },
                toggleMoveMode: { [weak self] in self?.toggleMoveMode() },
                resetPosition: { [weak self] in self?.resetPosition() },
                closePopover: { [weak self] in self?.statusPopover?.performClose(nil) }
            )
            popover.contentViewController = NSHostingController(rootView: root)
            statusPopover = popover
        }
        statusPopover?.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        statusPopover?.contentViewController?.view.window?.makeKey()
    }

    private func applyActivationPolicy(hideDockIcon: Bool) {
        let desired: NSApplication.ActivationPolicy = hideDockIcon ? .accessory : .regular
        guard NSApp.activationPolicy() != desired else { return }
        NSApp.setActivationPolicy(desired)
        if desired == .regular, settingsWindow?.isVisible == true {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func updateStatusBarBadge() {
        guard let button = statusItem?.button else { return }
        if preferences.settings.showMenuBarCount && !siteStore.enabledSites.isEmpty {
            button.title = " " + model.totalToday.formatted()
            button.imagePosition = .imageLeading
        } else {
            button.title = ""
            button.imagePosition = .imageOnly
        }
    }

    private func apply(_ settings: TileSettings) {
        applyActivationPolicy(hideDockIcon: settings.hideDockIcon)
        hideDockIconItem.state = settings.hideDockIcon ? .on : .off
        floatItem.state = settings.floatAboveWindows ? .on : .off
        model.updateRefreshInterval(seconds: settings.refreshIntervalSeconds)
        updateStatusBarBadge()
        if tile.frame.size != settings.size {
            var frame = requestedResizeFrame ?? tile.frame
            if requestedResizeFrame == nil {
                frame.origin.y = frame.maxY - settings.height
                frame.size = settings.size
            }
            if let screen = tile.screen { frame = fitted(frame, to: screen) }
            tile.setFrame(frame, display: true)
            savePlacement()
        }

        if settings.locked && settings.resizingLocked && moving { setMoveMode(false) }
        // RFO2: Respect floating HUD pin setting alongside interactive move mode.
        tile.level = (moving || settings.floatAboveWindows) ? .floating : desktopLevel
        dragSurface.isHidden = settings.locked
        resizeSurface.isHidden = settings.resizingLocked
        lockItem.title = settings.locked && settings.resizingLocked ? "Unlock Tile" : "Lock Tile"
        lockItem.state = settings.locked && settings.resizingLocked ? .on : .off
        moveItem.isEnabled = !settings.locked || !settings.resizingLocked
        resetItem.isEnabled = !settings.locked
        tileBase.material = settings.glass ? .popover : .menu
        updateHandles()
    }

    private func updateHandles() {
        let bounds = tileBase.bounds
        dragSurface.frame = moving ? bounds : NSRect(x: 0, y: bounds.height - 40, width: bounds.width, height: 40)
        resizeSurface.frame = bounds
        tile.invalidateCursorRects(for: dragSurface)
        tile.invalidateCursorRects(for: resizeSurface)
    }

    private func savePlacement() {
        UserDefaults.standard.set(NSStringFromRect(tile.frame), forKey: placementKey)
    }

    private func fitted(_ frame: NSRect, to screen: NSScreen) -> NSRect {
        let visible = screen.visibleFrame
        var result = frame
        result.origin.x = max(visible.minX, min(frame.minX, visible.maxX - frame.width))
        result.origin.y = max(visible.minY, min(frame.minY, visible.maxY - frame.height))
        return result
    }

    private func restorePlacement() {
        let previous = UserDefaults.standard.string(forKey: placementKey) ??
            UserDefaults.standard.persistentDomain(forName: "com.ryansito.websitevisits")?[placementKey] as? String
        if let previous {
            let stored = NSRectFromString(previous)
            let center = NSPoint(x: stored.midX, y: stored.midY)
            if let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(center) }) {
                let size = preferences.settings.size
                let frame = NSRect(x: stored.minX, y: stored.maxY - size.height, width: size.width, height: size.height)
                tile.setFrame(fitted(frame, to: screen), display: true)
                updateHandles()
                return
            }
        }
        positionBesideLocation()
    }

    private func positionBesideLocation() {
        guard let screen = NSScreen.screens.first(where: { $0.localizedName.contains("DELL") })
                ?? NSScreen.screens.dropFirst().first ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let reserve: CGFloat = NSScreen.screens.count > 1 ? 358 : 0
        tile.setFrameTopLeftPoint(NSPoint(x: max(visible.minX, visible.maxX - tile.frame.width - reserve - 16),
                                        y: visible.maxY - 16))
    }

    private func setMoveMode(_ enabled: Bool) {
        moving = enabled
        moveItem.title = moving ? "Finish Moving or Resizing" : "Move or Resize…"
        tile.level = (moving || preferences.settings.floatAboveWindows) ? .floating : desktopLevel
        updateHandles()
        tile.orderFrontRegardless()
    }

    @objc private func toggleMoveMode() {
        guard !preferences.settings.locked || !preferences.settings.resizingLocked else { return }
        setMoveMode(!moving)
        if !moving, let screen = tile.screen {
            tile.setFrame(fitted(tile.frame, to: screen), display: true)
            savePlacement()
        }
    }

    @objc private func toggleDockIcon() {
        preferences.settings.hideDockIcon.toggle()
    }

    // RFO2: Toggles floating HUD mode from the status bar menu.
    @objc private func toggleFloatAboveWindows() {
        preferences.settings.floatAboveWindows.toggle()
    }

    @objc private func toggleLock() {
        var settings = preferences.settings
        let lock = !settings.locked || !settings.resizingLocked
        settings.locked = lock
        settings.resizingLocked = lock
        preferences.settings = settings
    }

    @objc private func resetPosition() {
        guard !preferences.settings.locked else { return }
        positionBesideLocation()
        savePlacement()
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let view = SettingsView(preferences: preferences, model: model, siteStore: siteStore, resetPosition: { [weak self] in self?.resetPosition() })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: 480),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: view)
            window.title = "WebTickr Settings"
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func refresh() { model.refresh() }
    @objc private func openDashboard() { NSWorkspace.shared.open(Analytics.dashboard) }

    @objc private func setToken() {
        let alert = NSAlert()
        alert.messageText = "Connect Cloudflare Analytics"
        alert.informativeText = "Enter a read-only analytics token to store in your Mac’s Keychain."
        alert.addButton(withTitle: "Save Token")
        alert.addButton(withTitle: "Cancel")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 315, height: 25))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let token = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        if Analytics.saveToken(token) {
            model.refresh()
        } else {
            let error = NSAlert()
            error.messageText = "The token couldn’t be saved to Keychain."
            error.runModal()
        }
    }
}

@main struct WebTickrApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        delegate.configureActivationPolicy()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}
