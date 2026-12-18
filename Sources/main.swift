import AppKit
import Combine
import ServiceManagement
import SwiftUI

// Private APIs to cover the Touch Bar in system-modal mode (DFRFoundation and hidden NSTouchBar class methods).
// MTMR and Pock use the same approach.
enum DFR {
    private static let library = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_LAZY)

    static func setControlStripPresence(_ identifier: String, _ show: Bool) {
        typealias F = @convention(c) (CFString, Bool) -> Void
        guard let f = dlsym(library, "DFRElementSetControlStripPresenceForIdentifier") else { return }
        unsafeBitCast(f, to: F.self)(identifier as CFString, show)
    }

    static func setShowsCloseBox(_ show: Bool) {
        typealias F = @convention(c) (Bool) -> Void
        guard let f = dlsym(library, "DFRSystemModalShowsCloseBoxWhenFrontMost") else { return }
        unsafeBitCast(f, to: F.self)(show)
    }

    private static func classMethod(_ cls: AnyClass, _ names: [String]) -> (Selector, IMP)? {
        for name in names {
            let sel = NSSelectorFromString(name)
            if let m = class_getClassMethod(cls, sel) { return (sel, method_getImplementation(m)) }
        }
        return nil
    }

    /// placement 1 covers the whole bar; 0 leaves the Control Strip to macOS
    static func present(_ tb: NSTouchBar, trayIdentifier: String, placement: Int64 = 1) {
        guard let (sel, imp) = classMethod(NSTouchBar.self, ["presentSystemModalTouchBar:placement:systemTrayItemIdentifier:",
                                                              "presentSystemModalFunctionBar:placement:systemTrayItemIdentifier:"])
        else { return }
        typealias F = @convention(c) (AnyClass, Selector, NSTouchBar, Int64, NSString) -> Void
        unsafeBitCast(imp, to: F.self)(NSTouchBar.self, sel, tb, placement, trayIdentifier as NSString)
    }

    static func minimize(_ tb: NSTouchBar) { callClassMethod(NSTouchBar.self, ["minimizeSystemModalTouchBar:", "minimizeSystemModalFunctionBar:"], tb) }
    static func dismiss(_ tb: NSTouchBar) { callClassMethod(NSTouchBar.self, ["dismissSystemModalTouchBar:", "dismissSystemModalFunctionBar:"], tb) }
    static func addSystemTrayItem(_ o: NSTouchBarItem) { callClassMethod(NSTouchBarItem.self, ["addSystemTrayItem:"], o) }
    static func removeSystemTrayItem(_ o: NSTouchBarItem) { callClassMethod(NSTouchBarItem.self, ["removeSystemTrayItem:"], o) }

    private static func callClassMethod(_ cls: AnyClass, _ names: [String], _ arg: AnyObject) {
        guard let (sel, imp) = classMethod(cls, names) else { return }
        typealias F = @convention(c) (AnyClass, Selector, AnyObject) -> Void
        unsafeBitCast(imp, to: F.self)(cls, sel, arg)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSTouchBarDelegate, NSMenuDelegate {
    let state = AppState()
    let modalTouchBar = NSTouchBar()
    let mainItemIdentifier = NSTouchBarItem.Identifier("com.yukselozge.glassbar.ana")
    let trayIdentifier = NSTouchBarItem.Identifier("com.yukselozge.glassbar.tepsi")
    lazy var trayItem: NSCustomTouchBarItem = {
        let o = NSCustomTouchBarItem(identifier: trayIdentifier)
        let b = NSButton(image: NSImage(systemSymbolName: "sparkles", accessibilityDescription: "GlassBar")!,
                         target: self, action: #selector(show))
        o.view = b
        return o
    }()
    private lazy var trayButton = trayItem.view
    var statusItem: NSStatusItem!
    var isMinimized = false
    private var isPresented = false
    private var barRestore: DispatchWorkItem?
    let panelTouchBar = NSTouchBar()
    let panelItemIdentifier = NSTouchBarItem.Identifier("com.yukselozge.glassbar.widgets")
    // the system close box can dismiss the panel behind our back
    private var isPanelOpen: Bool { panelTouchBar.isVisible }
    private var watchers: [AnyCancellable] = []
    private var panelWatch: NSKeyValueObservation?
    /// Original hands the bar back to macOS; the widgets move into the Control Strip
    var usesSystemBar: Bool { state.theme.id == "original" }
    var observers: [Any] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        Theme.current = state.theme
        state.observeNowPlaying()
        if !SystemControl.hasAccessibility { SystemControl.requestAccessibility() }
        state.refresh()
        Volume.observe { [weak self] in self?.state.refreshVolume() }
        state.frontAppChanged(NSWorkspace.shared.frontmostApplication)
        state.showAppOwnControls = { [weak self] in self?.minimize() }
        AudioCapture.dynamicRange = state.sensitivity.dynamicRange
        AudioCapture.decay = state.smoothness.decay
        state.refreshBackdropImage()

        modalTouchBar.delegate = self
        modalTouchBar.defaultItemIdentifiers = [mainItemIdentifier]
        DFR.addSystemTrayItem(trayItem)
        DFR.setControlStripPresence(trayIdentifier.rawValue, true)
        DFR.setShowsCloseBox(false)
        // the normal app dismisses its bar while quitting; present ours after that
        panelTouchBar.delegate = self
        // closing the panel takes our Control Strip item with it; put it back
        panelWatch = panelTouchBar.observe(\.isVisible, options: [.new]) { [weak self] _, change in
            guard change.newValue == false else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.setTrayView(self.trayItem.view)
                self.updateTray()
            }
        }
        panelTouchBar.defaultItemIdentifiers = [panelItemIdentifier]
        state.toggleWidgetPanel = { [weak self] in self?.toggleWidgetPanel() }
        _ = trayButton
        updateTray()
        if usesSystemBar {
            isMinimized = true
        } else if Edition.isBeta && Edition.quitReleaseApp() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in if self?.isMinimized == false { self?.show() } }
        } else {
            show()
        }
        state.$theme.map(\.id).removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateTray(); self?.applyOwnBarApps() }.store(in: &watchers)
        WidgetSettings.shared.$strip.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateTray() }.store(in: &watchers)

        setUpStatusMenu()
        if !Edition.isBeta { UpdateChecker.shared.start() }
        if let z = UserDefaults.standard.string(forKey: "testUpdateZip"), let v = UserDefaults.standard.string(forKey: "testUpdateVersion") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { UpdateChecker.shared.installLocal(URL(fileURLWithPath: z), version: v) }
        }

        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self else { return }
            self.state.frontAppChanged(n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            self.applyOwnBarApps()
        })
        observers.append(ws.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.state.objectWillChange.send()
        })
        observers.append(ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.state.spaces = Spaces.state()
            if self?.state.backdrop == .wallpaper { self?.state.refreshBackdropImage() }
        })
        // when Spotiw is opened manually and closed with its X, GlassBar comes back instead of the system's old bar
        observers.append(DistributedNotificationCenter.default().addObserver(forName: .init(Spotiw.identifier + ".didHide"), object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.isMinimized else { return }
            self.show()
        })

        // F1–F12 while fn is held
        let fn: (NSEvent) -> Void = { [weak self] e in
            let isPressed = e.modifierFlags.contains(.function)
            if self?.state.fn != isPressed { self?.state.fn = isPressed }
        }
        observers.append(NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: fn) as Any)
        observers.append(NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { fn($0); return $0 } as Any)

        // the physical esc closes the Siri pill and the slider too
        observers.append(NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            self?.state.lastInput = Date()
            if e.keyCode == 53 { self?.state.handleEsc() }
        } as Any)
        observers.append(NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            self?.state.lastInput = Date()
        } as Any)

        startTimers()
        // nothing to read while the screen is off or locked
        for (name, center) in [(NSWorkspace.screensDidSleepNotification, ws), (NSWorkspace.sessionDidResignActiveNotification, ws),
                               (Notification.Name("com.apple.screenIsLocked"), DistributedNotificationCenter.default())] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.stopTimers() })
        }
        for (name, center) in [(NSWorkspace.screensDidWakeNotification, ws), (NSWorkspace.sessionDidBecomeActiveNotification, ws),
                               (Notification.Name("com.apple.screenIsUnlocked"), DistributedNotificationCenter.default())] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.startTimers()
                self?.restoreBarSoon()
            })
        }
        applyOwnBarApps()

        // for screenshot testing: open GlassBar.app --args -testPanel expanded|brightness|volume|siri|fn|…
        // (-testApp <bundle id> shows that app's controls whatever is in front)
        if let id = UserDefaults.standard.string(forKey: "testApp") { state.previewBundleID = id }
        switch UserDefaults.standard.string(forKey: "testPanel") {
        case "expanded": state.panel = .expanded
        case "brightness": state.panel = .brightness
        case "volume": state.panel = .volume
        case "liveVolume":
            // imitates pressing the volume button and sliding: 4 seconds of movement
            for i in 0..<80 { DispatchQueue.main.asyncAfter(deadline: .now() + 1 + Double(i) * 0.05) { self.state.liveSlide(.volume, CGFloat(i % 40) * 4 - 60) } }
        case "siri": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.state.isSiriActive = true; Microphone.shared.start() }
        case "siriDemo": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.state.isSiriActive = true }
        case "fn": state.fn = true
        case "emoji": state.panel = .emoji
        case "menuBar": state.showMenuBar()
        case "menuBarMenu":
            state.showMenuBar()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                if self.state.menuBarMenus.count > 2 { let m = self.state.menuBarMenus[2]; self.state.openMenu(m.title, m.element) }
            }
        case "nowPlaying": state.panel = .nowPlaying
        case "stripEditor": state.isEditingControlStrip = true
        case "wake":
            // the bar goes away, then a wake brings it back
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { DFR.dismiss(self.modalTouchBar) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) { NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil) }
        case "motion":
            // the fluid changes one after another (with -barMode app, and -testSlowMotion to look at single frames);
            // panels close with their ✕, the first button
            let close: CGFloat = state.showsEsc ? 71 : 3
            let steps: [(Double, () -> Void)] = [
                (3, { self.state.panel = .brightness }), (9, { self.state.panel = .app }),
                (15, { self.pressed(at: self.state.collapsedStripFrame?.minX ?? self.state.width - 260, 32); self.state.panel = .expanded }),
                (21, { self.pressed(at: close, 32); self.state.panel = .app }),
                (27, { self.state.objectWillChange.send(); self.state.previewBundleID = "com.apple.Safari" }),
                (33, { self.state.objectWillChange.send(); self.state.previewBundleID = "com.apple.calculator" }),
                (39, { self.state.objectWillChange.send(); self.state.previewBundleID = nil; self.pressed(at: self.state.width - 330, 52); self.state.panel = .nowPlaying }),
                (45, { self.pressed(at: close, 32); self.state.panel = .app }),
                (51, { self.pressed(at: 48, 40); self.state.panel = .emoji }), (57, { self.pressed(at: close, 32); self.state.panel = .app }),
                (63, { self.pressed(at: self.state.width - 42, 40); self.state.isSiriActive = true }), (69, { self.state.isSiriActive = false }),
                (75, { self.state.fn = true }), (81, { self.state.fn = false }),
            ]
            for (t, step) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: step) }
        case "entrance":
            // the launch wave again, once the bar is surely on screen
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                self.state.entrance = 0
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { withAnimation(Springs.entrance) { self.state.entrance = 1 } }
            }
        case "siriMotion":
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.pressed(at: self.state.width - 42, 40); self.state.isSiriActive = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 9) { self.state.isSiriActive = false }
        case "dockMotion":
            // the front app's highlight moving along the Dock (with -barMode dock)
            for (i, id) in ["com.apple.finder", "com.apple.Safari", "com.apple.MobileSMS", "com.apple.mail", "com.apple.finder"].enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3 + Double(i) * 4) { self.state.objectWillChange.send(); self.state.previewBundleID = id }
            }
        case "feedback": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { FeedbackWindow.open() }
        case "themeZip":
            // a theme zipped for sharing and installed back from that zip (-testTheme <id>)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                guard let t = ThemeStore.shared.theme(id: UserDefaults.standard.string(forKey: "testTheme") ?? "") else { return }
                do {
                    let zip = try ThemeStore.shared.zip(t)
                    let back = try ThemeStore.shared.installZip(zip)
                    SystemControl.log("test: zipped \(t.id) to \(zip.path), installed back as \(back.id)")
                } catch { SystemControl.log("test: theme zip failed: \(error)") }
            }
        case "hubClose":
            // memory testing: the Hub opens and closes again
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Hub.open(self.state, .featured) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { Hub.close() }
        case "hub": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Hub.open(self.state, .installed) }
        case "store": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Hub.open(self.state, .featured) }
        case "layouts": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Hub.open(self.state, .featured, .layouts) }
        case "tabs": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.state.showTabs() }
        case "dockSettings": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Hub.open(self.state, .dock) }
        case "settings": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Hub.open(self.state, .general) }
        case "stripSettings": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Hub.open(self.state, .controlStrip) }
        case "studio": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Hub.open(self.state, .studio) }
        case "widgetPanel": DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.toggleWidgetPanel() }
        case "widgets": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Hub.open(self.state, .widgets) }
        case "layoutEditor": DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Hub.open(self.state, .layoutEditor) }
        case "publish": DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if let t = ThemeStore.shared.userThemes.first, let s = try? Submission.theme(t) { PublishWindow.open(s) }
        }
        case nil where !launchedAtLogin: DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Hub.open(self.state, .featured) }
        default: break
        }
        // the bar drawn to a PNG without the screen (works while the Mac is locked): -testSnapshot /path/bar.png
        if let path = UserDefaults.standard.string(forKey: "testSnapshot") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let r = ImageRenderer(content: TouchBarView(d: self.state))
                r.scale = 2
                r.proposedSize = ProposedViewSize(width: self.state.width, height: Metrics.barHeight)
                if let cg = r.cgImage { try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
            }
        }
        // fluid changes drawn at fixed points of their progress: -testMorphFrames /folder (with -barMode app)
        if let dir = UserDefaults.standard.string(forKey: "testMorphFrames") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.drawMorphFrames(URL(fileURLWithPath: dir)) }
        }
    }

    /// a test stand-in for a finger let go of a button at `x`
    private func pressed(at x: CGFloat, _ width: CGFloat) {
        PressOrigin.frame = CGRect(x: x, y: 2, width: width, height: Metrics.buttonHeight)
        PressOrigin.at = Date()
    }

    @MainActor private func drawMorphFrames(_ dir: URL) {
        @MainActor func save<V: View>(_ v: V, _ name: String) {
            let r = ImageRenderer(content: v)
            r.scale = 2
            r.proposedSize = ProposedViewSize(width: state.width, height: Metrics.barHeight)
            if let cg = r.cgImage { try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png")) }
        }
        let steps: [CGFloat] = [0, 0.15, 0.3, 0.5, 0.7, 0.85, 1]
        for (panel, name) in [(AppState.Panel.app, "app"), (.brightness, "bright"), (.expanded, "expand")] {
            for p in steps where panel != .app || p == 1 {
                state.panel = panel
                save(TouchBarView(d: state).environment(\.morphProgress, p), "\(name)_\(Int(p * 100))")
            }
        }
        state.panel = .app
        // two apps crossing
        let old = AppState(), new = AppState()
        old.isPreview = true; new.isPreview = true
        old.theme = state.theme; new.theme = state.theme
        old.previewBundleID = "com.apple.Safari"; new.previewBundleID = "com.apple.calculator"
        for p in steps {
            let v = ZStack(alignment: .leading) {
                HStack(spacing: Metrics.spacing) { SafariControls(d: old) }.modifier(LiquidSwap(p: 1 - p, isInsertion: false))
                HStack(spacing: Metrics.spacing) { CalculatorControls(d: new) }.modifier(LiquidSwap(p: p, isInsertion: true))
            }
            .frame(width: state.width - 300, height: Metrics.barHeight).background(Color.black)
            .environment(\.theme, state.theme).font(state.theme.font(14))
            save(v, "swap_\(Int(p * 100))")
        }
        SystemControl.log("test: morph frames in \(dir.path)")
    }

    // opening the app again from Finder or Launchpad while it runs shows the store
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        Hub.open(state, .featured)
        return false
    }

    // the login item shouldn't pop the Hub up every time the Mac starts; SMAppService doesn't always
    // set the login-item flag, so a launch in the first two minutes after boot counts as one too
    var launchedAtLogin: Bool {
        let e = NSAppleEventManager.shared().currentAppleEvent
        if e?.eventID == kAEOpenApplication, e?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem { return true }
        return ProcessInfo.processInfo.systemUptime < 120
    }

    var timers: [Timer] = []

    func startTimers() {
        guard timers.isEmpty else { return }
        let slow = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.state.tickNowPlaying()
            self?.state.refreshContact()
            self?.state.refreshCalendar()
            self?.state.refreshSafariVideo()
        }
        let fast = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            self?.state.refreshSuggestions()
            self?.state.refreshScreenshotTool()
            self?.state.refreshPhotosVideo()
        }
        // lets macOS wake the CPU once for these and other work
        slow.tolerance = 0.2
        fast.tolerance = 0.05
        timers = [slow, fast]
    }

    func stopTimers() {
        timers.forEach { $0.invalidate() }
        timers = []
    }

    func applicationWillTerminate(_ n: Notification) {
        if isPanelOpen { DFR.dismiss(panelTouchBar) }
        DFR.dismiss(modalTouchBar)
        DFR.setControlStripPresence(trayIdentifier.rawValue, false)
        DFR.removeSystemTrayItem(trayItem)
    }

    func touchBar(_ tb: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if identifier == panelItemIdentifier {
            let o = NSCustomTouchBarItem(identifier: identifier)
            let v = NSHostingView(rootView: SystemWidgetPanel(d: state))
            v.translatesAutoresizingMaskIntoConstraints = false
            // wider than the app area can be, so the panel always fills it
            let w = v.widthAnchor.constraint(equalToConstant: state.width)
            w.priority = .defaultLow
            NSLayoutConstraint.activate([w, v.heightAnchor.constraint(equalToConstant: Metrics.barHeight)])
            o.view = v
            return o
        }
        guard identifier == mainItemIdentifier else { return nil }
        let o = NSCustomTouchBarItem(identifier: identifier)
        let hostingView = LoggingHostingView(rootView: TouchBarView(d: state))
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        let w = hostingView.widthAnchor.constraint(equalToConstant: state.width)
        w.priority = .defaultHigh
        NSLayoutConstraint.activate([w, hostingView.heightAnchor.constraint(equalToConstant: Metrics.barHeight)])
        o.view = hostingView
        return o
    }

    @objc func show() {
        if usesSystemBar { isMinimized = true; return }
        isMinimized = false
        isPresented = true
        state.refresh()
        DFR.present(modalTouchBar, trayIdentifier: trayIdentifier.rawValue)
    }

    /// After sleep or a locked screen the bar can stay black until GlassBar is restarted, so it's put up again with
    /// a new view. Waking sends several notifications at once and the Touch Bar needs a moment of its own.
    private func restoreBarSoon() {
        barRestore?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.restoreBar() }
        barRestore = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func restoreBar() {
        guard isPresented, !isMinimized, !usesSystemBar else { return }
        SystemControl.log("bar: put back after wake (was visible: \(modalTouchBar.isVisible))")
        DFR.dismiss(modalTouchBar)
        modalTouchBar.defaultItemIdentifiers = []
        modalTouchBar.defaultItemIdentifiers = [mainItemIdentifier]
        show()
    }

    @objc func minimize() {
        isMinimized = true
        if isPresented { DFR.minimize(modalTouchBar) }
    }

    /// The widgets take the app area while Apple's Control Strip stays; the same tap gives the app its controls back.
    func toggleWidgetPanel() {
        if isPanelOpen {
            DFR.dismiss(panelTouchBar)
        } else if usesSystemBar, !WidgetSettings.shared.strip.isEmpty {
            DFR.present(panelTouchBar, trayIdentifier: trayIdentifier.rawValue, placement: 0)
        }
    }

    /// the Control Strip keeps drawing the old view unless the item is added again
    private func setTrayView(_ v: NSView) {
        DFR.removeSystemTrayItem(trayItem)
        trayItem.view = v
        DFR.addSystemTrayItem(trayItem)
    }

    /// The Control Strip item: the button that brings GlassBar back, or the widgets while macOS draws the bar.
    func updateTray() {
        let hasWidgets = !WidgetSettings.shared.strip.isEmpty
        if usesSystemBar && hasWidgets {
            if !(trayItem.view is NSHostingView<SystemBarWidgets>) {
                let v = NSHostingView(rootView: SystemBarWidgets(d: state))
                v.translatesAutoresizingMaskIntoConstraints = false
                v.heightAnchor.constraint(equalToConstant: Metrics.barHeight).isActive = true
                setTrayView(v)
            }
        } else if trayItem.view !== trayButton {
            setTrayView(trayButton)
        }
        if isPanelOpen && !(usesSystemBar && hasWidgets) { toggleWidgetPanel() }
        DFR.setControlStripPresence(trayIdentifier.rawValue, !usesSystemBar || hasWidgets)
    }

    /// In apps on the "own Touch Bar" list GlassBar steps aside; it comes back when another app is in front.
    func applyOwnBarApps() {
        if usesSystemBar {
            // dismissed, not minimized: the widget panel is presented over the same area
            if isPresented { DFR.dismiss(modalTouchBar); isPresented = false }
            isMinimized = true
        } else if state.ownBarApps.contains(state.frontBundleID) {
            if !isMinimized { minimize() }
        } else if isMinimized {
            show()
        }
    }

    // MARK: menu bar
    /// Monochrome version of the app icon: the bar, two buttons and a wave (template; white/black in the menu bar).
    static func menuBarIcon() -> NSImage {
        let icon = NSImage(size: NSSize(width: Edition.isBeta ? 34 : 26, height: 16), flipped: false) { _ in
            if Edition.isBeta {
                ("β" as NSString).draw(at: NSPoint(x: 27, y: 1), withAttributes: [.font: NSFont.systemFont(ofSize: 10, weight: .bold)])
            }
            let outline = NSBezierPath(roundedRect: NSRect(x: 1, y: 3, width: 24, height: 10), xRadius: 5, yRadius: 5)
            outline.lineWidth = 1.4
            outline.stroke()
            for x in [4.0, 8.0] {
                NSBezierPath(roundedRect: NSRect(x: x, y: 5.5, width: 3, height: 5), xRadius: 1, yRadius: 1).fill()
            }
            let wave = NSBezierPath()
            for i in 0...24 {
                let u = Double(i) / 24
                let point = NSPoint(x: 12.5 + u * 10, y: 8 + 2.6 * pow(sin(.pi * u), 2) * sin(u * .pi * 3.2))
                i == 0 ? wave.move(to: point) : wave.line(to: point)
            }
            wave.lineWidth = 1.2
            wave.lineCapStyle = .round
            wave.stroke()
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = "GlassBar"
        return icon
    }

    func setUpStatusMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = AppDelegate.menuBarIcon()
        let m = NSMenu()
        m.delegate = self
        statusItem.menu = m
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        if let version = UpdateChecker.shared.latestVersion {
            m.addItem(withTitle: String(format: L("Update available: GlassBar %@…"), version), action: #selector(openUpdatePage), keyEquivalent: "").target = self
            m.addItem(.separator())
        }
        if Edition.isBeta {
            m.addItem(withTitle: L("Switch Back to GlassBar"), action: #selector(switchToRelease), keyEquivalent: "").target = self
            m.addItem(.separator())
        }
        m.addItem(withTitle: L("Show GlassBar"), action: #selector(show), keyEquivalent: "").target = self
        m.addItem(withTitle: L("App's Own Controls"), action: #selector(minimize), keyEquivalent: "").target = self
        m.addItem(withTitle: L("GlassBar Hub…"), action: #selector(openHub), keyEquivalent: "").target = self
        m.addItem(withTitle: L("Settings…"), action: #selector(openSettings), keyEquivalent: ",").target = self
        m.addItem(.separator())
        if !SystemControl.hasAccessibility {
            m.addItem(withTitle: L("Grant Accessibility Permission…"), action: #selector(requestPermission), keyEquivalent: "").target = self
        }
        if let name = state.frontApp?.localizedName {
            m.addItem(menuItem(String(format: L("Show Own Touch Bar for “%@”"), name), #selector(toggleOwnBar), state.ownBarApps.contains(state.frontBundleID)))
            m.addItem(menuItem(String(format: L("Always Show F1, F2 Keys for “%@”"), name), #selector(toggleAlwaysFKeys), state.alwaysFKeys.contains(state.frontBundleID)))
            m.addItem(.separator())
        }
        m.addItem(submenuItem(L("Touch Bar Shows"), BarMode.allCases.map { g in
            menuItem(g.name, #selector(selectBarMode(_:)), state.barMode == g, g.rawValue)
        }))
        let dock = DockSettings.shared
        m.addItem(submenuItem(L("Dock"), DockPreset.allCases.map { p in menuItem(p.name, #selector(selectDockPreset(_:)), dock.preset == p, p.rawValue) }
                              + [.separator(), menuItem(L("Dock Settings…"), #selector(openDockSettings), false)]))
        m.addItem(submenuItem(L("Press and Hold fn Key to Show"), BarMode.allCases.map { g in
            menuItem(g.name, #selector(selectFnBarMode(_:)), state.fnBarMode == g, g.rawValue)
        }))
        let themeItems = ThemeStore.shared.all.map { t in menuItem(t.displayName, #selector(selectTheme(_:)), state.theme.id == t.id, t.id) }
        m.addItem(submenuItem(L("Theme"), themeItems + [.separator(), menuItem(L("Play Theme Sounds"), #selector(toggleThemeSounds), ThemeSound.isEnabled),
                                                        menuItem(L("Theme Animations"), #selector(toggleThemeAnimations), state.themeAnimations),
                                                        .separator(),
                                                        menuItem(L("Get More Themes…"), #selector(openStore), false),
                                                        menuItem(L("Open Themes Folder"), #selector(openThemesFolder), false),
                                                        menuItem(L("Open Layouts Folder"), #selector(openLayoutsFolder), false),
                                                        menuItem(L("Reload Themes and Layouts"), #selector(reloadThemes), false)]))
        m.addItem(submenuItem(L("Color Temperature"), ColorTemperature.allCases.map { r in
            menuItem(r.name, #selector(selectColorTemperature(_:)), state.colorTemperature == r, r.rawValue)
        }))
        m.addItem(submenuItem(L("Background"), Backdrop.allCases.map { a in
            menuItem(a.name, #selector(selectBackdrop(_:)), state.backdrop == a, a.rawValue)
        }))
        m.addItem(menuItem(L("Show Control Strip"), #selector(toggleControlStrip), state.showsControlStrip))
        m.addItem(withTitle: L("Customize Control Strip…"), action: #selector(customizeControlStrip), keyEquivalent: "").target = self
        m.addItem(submenuItem(String(format: L("Control Strip Buttons (up to %d)"), StripButton.maxCount), StripButton.allCases.map { t in
            menuItem(t.name, #selector(toggleStripButton(_:)), state.stripButtons.contains(t), t.rawValue)
        }))
        m.addItem(menuItem(L("Show Typing Suggestions"), #selector(toggleSuggestions), state.showsSuggestions))
        m.addItem(submenuItem(L("Spotify player"), [
            menuItem(L("Album cover and sound bar"), #selector(toggleSpotifyPlayer), state.showsSpotifyPlayer),
            menuItem(L("Show album cover"), #selector(toggleArtwork), state.showsArtwork),
            .separator(),
            optionMenu(L("Where to show"), "placement", state.spotifyPlacement),
            optionMenu(L("Sound bar"), "style", state.waveStyle),
            optionMenu(L("Color"), "color", state.waveColor),
            optionMenu(L("Width"), "width", state.waveWidth),
            optionMenu(L("Sensitivity"), "sensitivity", state.sensitivity),
            optionMenu(L("Smoothness"), "smoothness", state.smoothness),
        ]))
        m.addItem(menuItem(L("esc Key on the Bar"), #selector(toggleEsc), state.showsEsc))
        let loginItem = m.addItem(withTitle: L("Open at Login"), action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        m.addItem(.separator())
        let versionItem = m.addItem(withTitle: Edition.isBeta ? "GlassBar Beta \(UpdateChecker.currentVersion)"
                                    : String(format: L("GlassBar %@"), UpdateChecker.currentVersion), action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        if !Edition.isBeta {
            m.addItem(withTitle: L("Check for Updates…"), action: #selector(checkForUpdates), keyEquivalent: "").target = self
        }
        m.addItem(withTitle: L("Send Feedback…"), action: #selector(sendFeedback), keyEquivalent: "").target = self
        m.addItem(withTitle: L("Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func menuItem(_ name: String, _ action: Selector, _ isSelected: Bool, _ value: String? = nil) -> NSMenuItem {
        let o = NSMenuItem(title: name, action: action, keyEquivalent: "")
        o.target = self
        o.state = isSelected ? .on : .off
        o.representedObject = value
        return o
    }

    private func submenuItem(_ name: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let o = NSMenuItem(title: name, action: nil, keyEquivalent: "")
        let menu = NSMenu()
        items.forEach(menu.addItem)
        o.submenu = menu
        return o
    }

    @objc func toggleEsc() { state.showsEsc.toggle() }
    @objc func toggleControlStrip() { state.showsControlStrip.toggle() }
    @objc func selectColorTemperature(_ o: NSMenuItem) {
        if let r = ColorTemperature(rawValue: o.representedObject as? String ?? "") { state.colorTemperature = r }
    }

    @objc func selectBackdrop(_ o: NSMenuItem) {
        guard let a = Backdrop(rawValue: o.representedObject as? String ?? "") else { return }
        if a == .customImage { chooseImage() } else { state.backdrop = a }
    }

    /// Lets the user pick a background image (the app runs in the background, so it's activated first).
    func chooseImage() { state.chooseBackdropImage() }
    @objc func toggleSuggestions() { state.showsSuggestions.toggle() }
    @objc func checkForUpdates() { UpdateChecker.shared.check(userInitiated: true) }
    @objc func openUpdatePage() { UpdateChecker.shared.openReleasePage() }
    @objc func toggleSpotifyPlayer() { state.showsSpotifyPlayer.toggle() }
    @objc func toggleArtwork() { state.showsArtwork.toggle() }

    private func optionMenu<T: MenuOption>(_ title: String, _ key: String, _ isSelected: T) -> NSMenuItem {
        submenuItem(title, T.allCases.map { menuItem($0.name, #selector(selectSpotifyOption(_:)), $0 == isSelected, key + ":" + $0.rawValue) })
    }

    @objc func selectSpotifyOption(_ o: NSMenuItem) {
        let p = (o.representedObject as? String ?? "").split(separator: ":").map(String.init)
        guard p.count == 2 else { return }
        switch p[0] {
        case "placement": state.spotifyPlacement = SpotifyPlacement(rawValue: p[1]) ?? state.spotifyPlacement
        case "style": state.waveStyle = WaveStyle(rawValue: p[1]) ?? state.waveStyle
        case "color": state.waveColor = WaveColor(rawValue: p[1]) ?? state.waveColor
        case "width": state.waveWidth = WaveWidth(rawValue: p[1]) ?? state.waveWidth
        case "sensitivity": state.sensitivity = Sensitivity(rawValue: p[1]) ?? state.sensitivity
        case "smoothness": state.smoothness = Smoothness(rawValue: p[1]) ?? state.smoothness
        default: break
        }
    }

    @objc func selectBarMode(_ o: NSMenuItem) {
        if let g = BarMode(rawValue: o.representedObject as? String ?? "") { state.barMode = g; state.panel = .app }
    }

    @objc func selectTheme(_ o: NSMenuItem) {
        if let t = ThemeStore.shared.theme(id: o.representedObject as? String ?? "") { state.apply(t) }
    }
    @objc func openHub() { Hub.open(state) }
    @objc func sendFeedback() { FeedbackWindow.open() }
    @objc func switchToRelease() { Edition.switchToReleaseApp() }
    @objc func openDockSettings() { Hub.open(state, .dock) }
    @objc func openSettings() { Hub.open(state, .general) }

    @objc func selectDockPreset(_ o: NSMenuItem) {
        guard let p = DockPreset(rawValue: o.representedObject as? String ?? "") else { return }
        DockSettings.shared.apply(p)
        state.barMode = .dock
        state.panel = .app
    }
    @objc func openStore() { Hub.open(state, .featured) }

    @objc func openThemesFolder() {
        try? FileManager.default.createDirectory(at: ThemeStore.shared.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(ThemeStore.shared.folder)
    }

    @objc func openLayoutsFolder() {
        try? FileManager.default.createDirectory(at: LayoutStore.shared.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(LayoutStore.shared.folder)
    }

    /// Picks up edits to theme.json and layout.json files; the theme on the bar is applied again from disk.
    @objc func reloadThemes() {
        ThemeStore.shared.reload()
        LayoutStore.shared.reload()
        state.theme = ThemeStore.shared.theme(id: state.theme.id) ?? .classic
        state.objectWillChange.send()
    }
    @objc func toggleThemeSounds() { Defaults.set("themeSounds", !ThemeSound.isEnabled) }
    @objc func toggleThemeAnimations() { state.themeAnimations.toggle() }

    /// Double-clicked .glasstheme files are installed and applied.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.pathExtension == "glasstheme" {
            do { state.apply(try ThemeStore.shared.install(url)) } catch {
                SystemControl.log("theme: could not install \(url.lastPathComponent): \(error)")
            }
        }
    }
    @objc func selectFnBarMode(_ o: NSMenuItem) {
        if let g = BarMode(rawValue: o.representedObject as? String ?? "") { state.fnBarMode = g }
    }

    @objc func customizeControlStrip() {
        state.panel = .app
        state.isEditingControlStrip = true
    }

    @objc func toggleStripButton(_ o: NSMenuItem) {
        if let t = StripButton(rawValue: o.representedObject as? String ?? "") { state.toggleStripButton(t) }
    }

    @objc func toggleOwnBar() {
        let p = state.frontBundleID
        if let i = state.ownBarApps.firstIndex(of: p) { state.ownBarApps.remove(at: i) } else { state.ownBarApps.append(p) }
        applyOwnBarApps()
    }

    @objc func toggleAlwaysFKeys() {
        let p = state.frontBundleID
        if let i = state.alwaysFKeys.firstIndex(of: p) { state.alwaysFKeys.remove(at: i) } else { state.alwaysFKeys.append(p) }
    }

    @objc func requestPermission() {
        SystemControl.requestAccessibility()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc func toggleLaunchAtLogin() {
        let s = SMAppService.mainApp
        if s.status == .enabled { try? s.unregister() } else { try? s.register() }
    }
}

/// Spotiw (github.com/Moryel/spotiw): a separate app that shows a Spotify player on the Touch Bar.
/// When its bar closes it posts a distributed "didHide" notification; GlassBar then comes back.
enum Spotiw {
    static let identifier = "com.yuksel.spotiw"
}

// The app used to be called TouchBar2: on first launch, copy settings over from the old identifier.
let legacyDomain = "com.yukselozge.TouchBar2"
if !Edition.isBeta && !UserDefaults.standard.bool(forKey: "ayarlarTasindi") && !UserDefaults.standard.bool(forKey: "legacySettingsCopied") {
    for (key, value) in UserDefaults.standard.persistentDomain(forName: legacyDomain) ?? [:]
    where UserDefaults.standard.object(forKey: key) == nil {
        UserDefaults.standard.set(value, forKey: key)
    }
    UserDefaults.standard.set(true, forKey: "legacySettingsCopied")
}
SettingsMigration.run()
Edition.importReleaseSettings()

// for diagnostics: ~/Library/Logs/GlassBar.log, started before the themes load so their problems end up in it
try? "\(Date()) launched · Accessibility: \(SystemControl.hasAccessibility ? "yes" : "NO") · model: \(Hardware.model) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString) · Touch Bar shows: \(InputLog.systemMode)\n"
    .write(to: Edition.logURL, atomically: true, encoding: .utf8)
let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.accessory)
app.run()
