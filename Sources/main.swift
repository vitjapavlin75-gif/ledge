import AppKit
import SwiftUI
import ServiceManagement
import Carbon.HIToolbox

enum Layout {
    static let windowW: CGFloat = 820
    static let windowH: CGFloat = 320
    static let peekW: CGFloat = 580
    static let peekBody: CGFloat = 96       // height of the peek below the camera strip
    static let fullW: CGFloat = 720
    static let fullH: CGFloat = 270
    static let liveWing: CGFloat = 40       // extra width on each side of the camera for the closed live activity
    static let closedTop: CGFloat = 6
    static let closedBottom: CGFloat = 11
}

/// closed = just the notch; peek = what you get on hover; full = after a click.
enum Stage { case closed, peek, full }

enum Tab: String, CaseIterable, Identifiable {
    case today = "Today", week = "Week", focus = "Focus", shelf = "Shelf", music = "Music"
    var id: String { rawValue }
    static let picker: [Tab] = [.today, .week, .focus, .shelf]   // Music opens from the song pill
}

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }      // so you can type a task
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class HostView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class NotchModel: ObservableObject {
    @Published var stage: Stage = .closed
    @Published var tab: Tab = .today
    @Published var notch = CGSize(width: 180, height: 32)
    @Published var hasNotch = true
    @Published var dropTargeted = false
    @Published var focusAddField = 0          // bump to put the cursor in "Add a task"
    @Published var hotKeyOK = false
    @Published var haptics = UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true {
        didSet { UserDefaults.standard.set(haptics, forKey: "haptics") }
    }
    /// Off: hovering opens the big panel. On: hovering shows the small card first, a click opens the rest.
    @Published var smallHoverFirst = UserDefaults.standard.bool(forKey: "smallHoverFirst") {
        didSet { UserDefaults.standard.set(smallHoverFirst, forKey: "smallHoverFirst") }
    }
    var draggingOut = false
    var holdUntil: Date?                      // stay open until then even if the mouse is elsewhere

    var isOpen: Bool { stage != .closed }

    func size(live: Bool) -> CGSize {
        switch stage {
        case .closed: CGSize(width: notch.width + Layout.closedTop * 2 + (live ? Layout.liveWing * 2 : 0), height: notch.height)
        case .peek: CGSize(width: Layout.peekW, height: notch.height + Layout.peekBody)
        case .full: CGSize(width: Layout.fullW, height: Layout.fullH)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = NotchModel()
    let media = MediaController()
    let shelf = ShelfStore()
    let day = DayStore()
    let cal = CalendarStore()
    var panel: NotchPanel!
    var timer: Timer?
    var hoverSince: Date?
    var outsideSince: Date?
    var dragCount = NSPasteboard(name: .drag).changeCount
    var hotKeyRef: EventHotKeyRef?

    func applicationDidFinishLaunching(_ note: Notification) {
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
            NSApp.terminate(nil); return
        }
        NSApp.setActivationPolicy(.accessory)
        buildPanel()
        placePanel()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.placePanel() }
        }
        // Watching the cursor needs no permissions, and keeps the window click-through while closed.
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 40.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == UInt16(kVK_Escape), let self, self.model.isOpen { self.close(); return nil }
            return e
        }
        day.onFinish = { [weak self] in self?.peekForAWhile() }
        day.calendar = cal
        cal.start()
        registerHotKey()
        media.start()
    }

    func buildPanel() {
        let size = NSSize(width: Layout.windowW, height: Layout.windowH)
        panel = NotchPanel(contentRect: NSRect(origin: .zero, size: size),
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 8)  // over the menu bar, under menus
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let root = RootView(model: model, media: media, shelf: shelf, day: day, cal: cal, menu: AppMenu(app: self))
        let host = HostView(rootView: root)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        panel.orderFrontRegardless()
    }

    func targetScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first
    }

    func placePanel() {
        guard let s = targetScreen() else { return }
        if s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            model.notch = CGSize(width: s.frame.width - l.width - r.width, height: s.safeAreaInsets.top)
            model.hasNotch = true
        } else {
            // No camera notch on this screen: draw a small one in the middle of the menu bar.
            let bar = s.frame.maxY - s.visibleFrame.maxY
            model.notch = CGSize(width: 190, height: bar > 10 ? bar : 24)
            model.hasNotch = false
        }
        panel.setFrame(NSRect(x: s.frame.midX - Layout.windowW / 2, y: s.frame.maxY - Layout.windowH,
                              width: Layout.windowW, height: Layout.windowH), display: true)
    }

    // MARK: hover

    var showsLive: Bool { day.focus != nil || media.showsLive }

    func tick() {
        guard let panel else { return }
        // `open build/Ledge.app --args -pinStage full` (or peek) keeps it open, for working on the layout.
        if let pin = UserDefaults.standard.string(forKey: "pinStage") {
            let s: Stage = pin == "peek" ? .peek : .full
            if model.stage != s { open(s) }
            if let t = UserDefaults.standard.string(forKey: "pinTab"), let tab = Tab(rawValue: t) { model.tab = tab }
            return
        }
        let m = NSEvent.mouseLocation
        let f = panel.frame
        let p = CGPoint(x: m.x - f.minX, y: f.maxY - m.y)     // top-left origin, like SwiftUI
        let buttons = NSEvent.pressedMouseButtons
        let pb = NSPasteboard(name: .drag).changeCount
        if buttons == 0 { dragCount = pb; model.draggingOut = false }
        let fileDrag = buttons != 0 && pb != dragCount && !model.draggingOut   // a file is being dragged in
        let now = Date()
        let size = model.size(live: showsLive)

        if model.stage == .closed {
            let hot = CGRect(x: (Layout.windowW - size.width) / 2 - 10, y: -4, width: size.width + 20, height: size.height + 8)
            if hot.contains(p), buttons == 0 || fileDrag {
                if hoverSince == nil { hoverSince = now }
                if fileDrag { open(.full, tab: .shelf) }
                else if now.timeIntervalSince(hoverSince!) > 0.07 { open(model.smallHoverFirst ? .peek : .full) }
            } else {
                hoverSince = nil
            }
            return
        }

        let r = CGRect(x: (Layout.windowW - size.width) / 2, y: 0, width: size.width, height: size.height)
            .insetBy(dx: -12, dy: -12)
        let inside = r.contains(p)
        if inside, fileDrag, model.stage != .full || model.tab != .shelf {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { model.tab = .shelf }
            open(.full)
        }
        if inside { model.holdUntil = nil }
        let held = model.holdUntil.map { now < $0 } ?? false
        if inside || model.draggingOut || panel.isKeyWindow || held {
            outsideSince = nil
        } else {
            if outsideSince == nil { outsideSince = now }
            if now.timeIntervalSince(outsideSince!) > 0.2 { close() }
        }
    }

    func open(_ stage: Stage, tab: Tab? = nil) {
        if let tab { model.tab = tab }
        guard model.stage != stage else { return }
        let wasClosed = model.stage == .closed
        hoverSince = nil
        outsideSince = nil
        if wasClosed { shelf.prune(); cal.reload() }
        model.stage = stage
        panel.ignoresMouseEvents = false
        media.setFast(true)
        if wasClosed, model.haptics { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
    }

    func close() {
        guard model.isOpen else { return }
        model.stage = .closed
        model.dropTargeted = false
        model.holdUntil = nil
        panel.ignoresMouseEvents = true
        if panel.isKeyWindow {   // hand the keyboard back to whatever you were using
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        media.setFast(false)
    }

    /// When a focus session ends, show it for a few seconds even if you aren't near the notch.
    func peekForAWhile() {
        guard model.stage == .closed else { return }
        open(.peek)
        model.holdUntil = Date().addingTimeInterval(6)
    }

    // MARK: ⌥Space: jump straight to "Add a task"

    func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.hotKeyPressed() }
            }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x4C444745), id: 1)   // 'LDGE'
        let status = RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
        model.hotKeyOK = status == noErr
    }

    func hotKeyPressed() {
        if model.stage == .full, panel.isKeyWindow { close(); return }
        open(.full, tab: .today)
        model.holdUntil = Date().addingTimeInterval(2)
        panel.makeKey()
        model.focusAddField += 1
    }
}

/// The "…" menu inside the notch.
@MainActor
struct AppMenu {
    weak var app: AppDelegate?

    func show() {
        guard let app else { return }
        let m = NSMenu()
        m.addItem(ClosureItem("Open at login", on: SMAppService.mainApp.status == .enabled) {
            do {
                if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
                else { try SMAppService.mainApp.register() }
            } catch {
                let a = NSAlert(); a.messageText = "Couldn't change login item"
                a.informativeText = error.localizedDescription; a.runModal()
            }
        })
        m.addItem(ClosureItem("Haptic bump when it opens", on: app.model.haptics) { app.model.haptics.toggle() })
        m.addItem(ClosureItem("Show a small card on hover first", on: app.model.smallHoverFirst) { app.model.smallHoverFirst.toggle() })
        m.addItem(.separator())
        m.addItem(ClosureItem("Show Apple Calendar events", on: app.cal.enabled) { app.cal.enabled.toggle() })
        m.addItem(ClosureItem("Put tasks with a time into Apple Calendar", on: app.cal.saveTasks) { app.cal.saveTasks.toggle() })
        if app.cal.enabled, !app.cal.hasAccess {
            m.addItem(ClosureItem(app.cal.needsAsk ? "Connect Apple Calendar…" : "Allow Calendar access in System Settings…") { app.cal.requestAccess() })
        }
        m.addItem(.separator())
        m.addItem(ClosureItem("Clear finished tasks") { app.day.clearDone() })
        m.addItem(ClosureItem("Clear shelf") { app.shelf.clear() })
        m.addItem(.separator())
        m.addItem(ClosureItem("Quit Ledge") { NSApp.terminate(nil) })
        m.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

final class ClosureItem: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, on: Bool? = nil, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        if let on { state = on ? .on : .off }
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
