import AppKit
import SwiftUI
import Combine

enum CompactMode: Equatable { case none, music, call, timer, power, school }

@MainActor
final class NotchState: ObservableObject {
    /// Aktuální stav pro služby (obnovují data jen, když je to vidět).
    static var isExpanded = false
    static var visibleTab: NotchTab = .home
    static func isVisible(_ tab: NotchTab) -> Bool { isExpanded && visibleTab == tab }
    @Published var isExpanded = false { didSet { NotchState.isExpanded = isExpanded } }
    @Published var selectedTab: NotchTab = .home { didSet { NotchState.visibleTab = selectedTab } }
    @Published var compact: CompactMode = .none
    @Published var geometry: NotchGeometry
    private var bag = Set<AnyCancellable>()

    init(geometry: NotchGeometry) {
        self.geometry = geometry
        let base = MusicService.shared.$now.combineLatest(CallsService.shared.$micInUse, CallsService.shared.$running)
        base.combineLatest(TimerService.shared.$total, PowerService.shared.$flash, BakalariService.shared.$school)
            .map { b, timerTotal, flash, school -> CompactMode in
                let (now, mic, apps) = b
                if flash != nil { return .power }
                if mic && !apps.isEmpty { return .call }
                if timerTotal > 0 { return .timer }
                switch school {
                case .breakTime: return .school
                case .lesson(_, let e) where e < 5 * 60: return .school
                default: break
                }
                if let n = now, n.isPlaying { return .music }
                return .none
            }
            .removeDuplicates()
            .sink { [weak self] m in withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) { self?.compact = m } }
            .store(in: &bag)
    }

    /// Šířka křídel po stranách notche ve sbaleném stavu.
    var wingWidth: CGFloat { compact == .none ? 0 : 74 }
    /// Výška rozbaleného panelu – rozvrh potřebuje víc místa.
    var expandedHeight: CGFloat { selectedTab == .bakalari ? (UserDefaults.standard.bool(forKey: "bakalariWeekView") ? 262 : 176) : geometry.expandedSize.height }
    var expandedSize: CGSize { CGSize(width: geometry.expandedSize.width, height: expandedHeight) }
    var expandedRect: CGRect { geometry.expandedRect(height: expandedHeight) }
    var collapsedSize: CGSize { CGSize(width: geometry.notchSize.width + 2 * wingWidth, height: geometry.notchSize.height) }
    var collapsedRect: CGRect { geometry.collapsedRect.insetBy(dx: -wingWidth, dy: 0) }
}

enum NotchTab: String, CaseIterable, Identifiable {
    case home, files, transit, calls, shot, notes, clipboard, timer, bakalari, settings
    var id: String { rawValue }
    /// Záložky zobrazené jako pilulky (nastavení má vlastní ikonu vpravo).
    static let all: [NotchTab] = [.home, .files, .transit, .calls, .shot, .notes, .clipboard, .timer, .bakalari]
    static var pills: [NotchTab] { all.filter { $0 == .home || !AppSettings.shared.disabledTabs.contains($0.rawValue) } }
    var icon: String {
        switch self {
        case .home: return "house.fill"; case .files: return "tray.full.fill"; case .transit: return "tram.fill"
        case .calls: return "phone.fill"; case .shot: return "camera.fill"; case .notes: return "note.text"; case .clipboard: return "doc.on.clipboard"; case .timer: return "timer"; case .bakalari: return "graduationcap.fill"; case .settings: return "gearshape.fill"
        }
    }
    var title: String {
        switch self {
        case .home: return L("Island"); case .files: return L("Tray"); case .transit: return L("Doprava")
        case .calls: return L("Hovory"); case .shot: return L("Shot"); case .notes: return L("Poznámky"); case .clipboard: return L("Schránka"); case .timer: return L("Časovač"); case .bakalari: return L("Rozvrh"); case .settings: return L("Nastavení")
        }
    }
}

@MainActor
final class NotchController {
    /// Zavření panelu odjinud (např. po otevření okna nastavení).
    static var closeRequest: (() -> Void)?
    /// Přepočet výšky panelu (např. Dnes/Týden).
    static var relayout: (() -> Void)?
    /// Přesun na jiný monitor (změna nastavení / připojení monitoru).
    static var relocate: (() -> Void)?
    private var geometry: NotchGeometry { state.geometry }
    private let state: NotchState
    private let panel: NotchPanel
    private var monitors: [Any] = []
    private var collapseWork: DispatchWorkItem?
    private var pollTimer: Timer?
    /// Otevřeno zkratkou: nesbalovat, dokud myš nepřijde a zase neodejde (nebo klik mimo / Esc).
    private var holdOpen = false
    private let cursorOverlay = NotchCursorOverlay()
    private var bag = Set<AnyCancellable>()

    init() {
        let g = NotchGeometry.detect()
        state = NotchState(geometry: g)
        panel = NotchPanel(frame: g.windowFrame)
        let host = FirstMouseHostingView(rootView: NotchRootView().environmentObject(state))
        host.sizingOptions = []   // nikdy neměnit velikost okna podle obsahu (jinak se panel posouvá dolů)
        host.safeAreaRegions = []  // okno leží přes výřez – SwiftUI by jinak obsah odsazovalo o výšku notche
        panel.contentView = host
        panel.contentView?.addSubview(cursorOverlay, positioned: .above, relativeTo: nil)
        panel.acceptsMouseMovedEvents = true
        // Při změně křídel (hudba / hovor): okno nejdřív roztáhnout na větší z obou velikostí,
        // nechat doběhnout animaci a teprve pak zmenšit – jinak se animace usekne.
        state.$compact.dropFirst().removeDuplicates().sink { [weak self] _ in
            guard let self, !self.state.isExpanded else { return }
            let big = self.collapsedWindowFrame(wing: 74)
            self.panel.setFrame(big, display: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                guard let self, !self.state.isExpanded else { return }
                self.syncWindowFrame(); self.updateCursorZone()
            }
        }.store(in: &bag)
        installMouseMonitors()
        NotchController.closeRequest = { [weak self] in self?.close() }
        NotchController.relocate = { [weak self] in self?.relocate(force: true) }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            // po připojení/odpojení monitoru se mění souřadnice všech obrazovek
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Task { @MainActor in self?.relocate(force: true) } }
        }
        NotchController.relayout = { [weak self] in
            guard let self else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { self.state.objectWillChange.send() }
            self.updateCursorZone()
        }
        // rozběhnout služby
        _ = ShelfService.shared; _ = TransitService.shared; _ = IntercityService.shared; _ = WeatherService.shared
        _ = CalendarService.shared; _ = ScreenshotService.shared; _ = DiscordRPC.shared; _ = ClipboardService.shared; _ = PowerService.shared; _ = BakalariService.shared
        DispatchQueue.global().async { SystemNowPlaying.shared.start() }
    }

    /// Otevře panel na dané záložce (globální zkratka).
    func open(tab: NotchTab) {
        state.selectedTab = tab
        holdOpen = true
        collapseWork?.cancel(); collapseWork = nil
        if !state.isExpanded { setExpanded(true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.panel.makeKeyAndOrderFront(nil) }
    }

    /// Zavře panel (Esc, výběr položky).
    func close() { Log.w("collapse: close()"); holdOpen = false; if state.isExpanded { setExpanded(false) } }

    func show() {
        syncWindowFrame()
        panel.orderFrontRegardless()
        updateCursorZone()
    }

    /// Sbaleno: okno je jen tak velké jako černý pruh, aby neblokovalo kliknutí do aplikací pod ním.
    /// Rozbaleno: okno má plnou velikost pro panel.
    private func syncWindowFrame(expanded: Bool? = nil) {
        let target: CGRect
        if expanded ?? state.isExpanded {
            target = geometry.windowFrame
        } else {
            target = collapsedWindowFrame(wing: state.wingWidth)
        }
        if panel.frame != target { panel.setFrame(target, display: true) }
    }

    private func collapsedWindowFrame(wing: CGFloat) -> CGRect {
        let r = geometry.collapsedRect.insetBy(dx: -wing, dy: 0)
        return CGRect(x: r.minX - 8, y: r.minY - 8, width: r.width + 16, height: r.height + 8) // rezerva na oušky a stín
    }

    /// Sbalený stav: celý černý pruh včetně křídel. Rozbalený stav: jen samotný výřez, aby šlo klikat na obsah.
    private func updateCursorZone() {
        cursorOverlay.setZone(state.isExpanded ? geometry.collapsedRect : state.collapsedRect)
    }

    private func installMouseMonitors() {
        // Polohu myši čteme přímo (30×/s) – události mouseMoved v oblasti výřezu nechodí spolehlivě
        // (kurzor pod kamerou macOS schovává), takže se panel dřív sbaloval, když jsi najel pod kameru.
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.handleMouseMoved() }
        }
        RunLoop.main.add(t, forMode: .common)   // i během hoveru / tažení (event tracking mode)
        pollTimer = t
        let down: (NSEvent) -> Void = { [weak self] _ in Task { @MainActor in self?.handleMouseDown() } }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: down) { monitors.append(m) }
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] e in
            if e.keyCode == 53, let self, self.state.isExpanded { self.close(); return nil }
            return e
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] e in
            if let self, self.state.isExpanded, self.state.expandedRect.contains(NSEvent.mouseLocation) { self.panel.makeKeyAndOrderFront(nil) }
            return e
        } as Any)
    }

    // MARK: fullscreen (hry, video): ostrůvek schovat, ukázat jen po najetí k hornímu okraji
    private var hiddenForFullscreen = false
    private var fullscreenActive = false
    private var lastFullscreenCheck = Date.distantPast

    /// Má aplikace v popředí okno přes celý displej? (CGWindowList – rozměry oken jdou číst bez oprávnění)
    private static func frontmostIsFullscreen(on screen: NSScreen) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.bundleIdentifier != "com.apple.finder" else { return false }
        let pid = app.processIdentifier
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
        let display = CGDisplayBounds(id)
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let wd = b["Width"], let ht = b["Height"] else { continue }
            let r = CGRect(x: x, y: y, width: wd, height: ht)
            if r.minX <= display.minX + 1, r.minY <= display.minY + 1, r.maxX >= display.maxX - 1, r.maxY >= display.maxY - 1 { return true }
        }
        return false
    }

    /// Vrací true, když je ostrůvek kvůli fullscreenu schovaný a hover se má ignorovat.
    private func updateFullscreenHiding(_ p: NSPoint) -> Bool {
        if state.isExpanded { return false }
        let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens[0]
        if Date().timeIntervalSince(lastFullscreenCheck) > 0.5 {
            lastFullscreenCheck = Date(); fullscreenActive = Self.frontmostIsFullscreen(on: screen)
        }
        let atTop = p.y >= screen.frame.maxY - 2 && abs(p.x - screen.frame.midX) < 260
        if fullscreenActive && !atTop {
            if !hiddenForFullscreen { hiddenForFullscreen = true; panel.orderOut(nil); cursorOverlay.setZone(.zero) }
            return true
        }
        if hiddenForFullscreen { hiddenForFullscreen = false; panel.orderFrontRegardless(); updateCursorZone() }
        return false
    }

    private var lastRelocateCheck = Date.distantPast
    /// Přestěhuje ostrůvek na monitor podle nastavení. Rozbalený panel se nikdy nestěhuje.
    private func relocate(force: Bool = false) {
        if state.isExpanded { return }
        let target = NotchGeometry.targetScreen()
        if !force, target == geometry.screen { return }
        let g = NotchGeometry.detect(on: target)
        if !force, g.screen.frame == geometry.screen.frame, g.notchSize == geometry.notchSize { return }
        state.geometry = g
        hiddenForFullscreen = false; lastFullscreenCheck = .distantPast
        syncWindowFrame()
        panel.orderFrontRegardless()
        updateCursorZone()
    }

    private func handleMouseMoved() {
        let p = NSEvent.mouseLocation
        if AppSettings.shared.displayMode == "mouse", !state.isExpanded, Date().timeIntervalSince(lastRelocateCheck) > 0.25 {
            lastRelocateCheck = Date()
            if !NSMouseInRect(p, geometry.screen.frame, false) { relocate() }
        }
        if updateFullscreenHiding(p) { return }
        var hotRect = state.isExpanded ? geometry.expandedRect.insetBy(dx: -24, dy: -24) : state.collapsedRect.insetBy(dx: -6, dy: -2)
        // Nahoru bez limitu: pod kamerou / nad horní hranou se poloha hlásí nespolehlivě, ale pořád jsme "uvnitř".
        hotRect.size.height += 200
        if hotRect.contains(p) {
            collapseWork?.cancel(); collapseWork = nil
            holdOpen = false   // myš dorazila – dál platí normální chování
            if !state.isExpanded { setExpanded(true) }
        } else if state.isExpanded, collapseWork == nil, !holdOpen {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.collapseWork = nil
                // znovu ověřit – myš se mohla mezitím vrátit
                var r = self.state.expandedRect.insetBy(dx: -24, dy: -24); r.size.height += 200
                guard !r.contains(NSEvent.mouseLocation), !self.holdOpen else { return }
                self.setExpanded(false)
            }
            collapseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
    }

    private func handleMouseDown() {
        if state.isExpanded, !state.expandedRect.contains(NSEvent.mouseLocation) { Log.w("collapse: click outside"); holdOpen = false; setExpanded(false) }
    }

    private func setExpanded(_ expanded: Bool) {
        if expanded {
            // Nejdřív zvětšit okno a nechat proběhnout layout – jinak SwiftUI animuje i posun středu
            // z malého okna do velkého a panel "přijede zleva".
            syncWindowFrame(expanded: true)
            panel.contentView?.layoutSubtreeIfNeeded()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { self.state.isExpanded = true }
                self.updateCursorZone()
            }
            return
        }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { state.isExpanded = false }
        do {
            panel.resignKey()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, !self.state.isExpanded else { return }
                self.syncWindowFrame(); self.updateCursorZone()
            }
        }
    }
}

/// Hosting view, které přijme první klik i když panel není aktivní (jinak by první klik jen "probudil" okno).
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }
}

/// Průhledný nonaktivující panel, který sedí přes výřez nad všemi okny.
final class NotchPanel: NSPanel {
    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = false
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
