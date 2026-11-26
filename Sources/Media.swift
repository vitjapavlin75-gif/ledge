import AppKit
import SwiftUI

enum Source: String, CaseIterable, Identifiable {
    case music, spotify, soundcloud
    var id: String { rawValue }

    var name: String {
        switch self {
        case .music: "Apple Music"
        case .spotify: "Spotify"
        case .soundcloud: "SoundCloud"
        }
    }
    var symbol: String {
        switch self {
        case .music: "music.note"
        case .spotify: "dot.radiowaves.right"
        case .soundcloud: "cloud.fill"
        }
    }
    var bundleID: String? {
        switch self {
        case .music: "com.apple.Music"
        case .spotify: "com.spotify.client"
        case .soundcloud: nil
        }
    }
    var tint: Color {
        switch self {
        case .music: Color(red: 0.98, green: 0.27, blue: 0.37)
        case .spotify: Color(red: 0.12, green: 0.84, blue: 0.38)
        case .soundcloud: Color(red: 1.0, green: 0.45, blue: 0.1)
        }
    }
    var canSeek: Bool { self != .soundcloud }
}

struct Track: Equatable {
    var id: String
    var title: String
    var artist: String
    var album: String = ""
    var isPlaying: Bool
    var duration: Double = 0      // seconds
    var position: Double = 0      // seconds, as of `stamp`
    var stamp = Date()
    var artworkURL: String?

    func position(at date: Date) -> Double {
        let p = position + (isPlaying ? date.timeIntervalSince(stamp) : 0)
        return duration > 0 ? min(max(p, 0), duration) : max(p, 0)
    }
}

@MainActor
final class MediaController: ObservableObject {
    /// nil means "whatever is playing".
    @Published var preferred: Source? = Source(rawValue: UserDefaults.standard.string(forKey: "source") ?? "") {
        didSet {
            UserDefaults.standard.set(preferred?.rawValue, forKey: "source")
            if preferred == .soundcloud { UserDefaults.standard.set(true, forKey: "soundcloudOn") }
            recompute(); poll()
        }
    }
    @Published private(set) var tracks: [Source: Track] = [:]
    @Published private(set) var active: Source?
    @Published private(set) var artwork: NSImage?
    @Published private(set) var accent: Color = .white
    @Published private(set) var blocked: Set<Source> = []      // Automation permission was refused

    private var lastPlaying: Source?
    private var artworkKey: String?
    private var timer: Timer?
    private var fast = false
    private var inFlight: Set<String> = []
    private let runner = ScriptRunner()

    var track: Track? { active.flatMap { tracks[$0] } }
    var showsLive: Bool { track?.isPlaying == true }
    var shownSource: Source? { preferred ?? active }
    private var soundcloudOn: Bool { preferred == .soundcloud || UserDefaults.standard.bool(forKey: "soundcloudOn") }

    func start() {
        let dnc = DistributedNotificationCenter.default()
        // Spotify and Music announce every play/pause/skip, so most updates arrive instantly and need no permission.
        dnc.addObserver(forName: .init("com.spotify.client.PlaybackStateChanged"), object: nil, queue: .main) { [weak self] n in
            let info = n.userInfo ?? [:]
            MainActor.assumeIsolated { self?.note(.spotify, info) }
        }
        dnc.addObserver(forName: .init("com.apple.Music.playerInfo"), object: nil, queue: .main) { [weak self] n in
            let info = n.userInfo ?? [:]
            MainActor.assumeIsolated { self?.note(.music, info) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] n in
            let id = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let self, let src = Source.allCases.first(where: { $0.bundleID == id }) else { return }
                self.set(src, nil)
            }
        }
        reschedule()
        poll()
    }

    func setFast(_ on: Bool) {
        fast = on
        reschedule()
        if on { poll() }
    }

    private func reschedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: fast ? 1.0 : 4.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    // MARK: reading

    private func note(_ src: Source, _ info: [AnyHashable: Any]) {
        let state = info["Player State"] as? String ?? ""
        if state == "Stopped" { set(src, nil); return }
        let old = tracks[src]
        let id = "\(info["Track ID"] ?? info["PersistentID"] ?? info["Name"] ?? "")"
        var t = Track(id: id,
                      title: info["Name"] as? String ?? old?.title ?? "",
                      artist: info["Artist"] as? String ?? old?.artist ?? "",
                      album: info["Album"] as? String ?? "",
                      isPlaying: state == "Playing")
        let ms = (info["Duration"] ?? info["Total Time"]) as? Double ?? 0
        t.duration = ms / 1000
        if let pos = info["Playback Position"] as? Double { t.position = pos }
        else if let old, old.id == id { t.position = old.position(at: Date()) }
        if old?.id == id { t.artworkURL = old?.artworkURL }
        set(src, t)
        poll()   // picks up the exact position and the artwork
    }

    func poll() {
        if isRunning(.spotify) {
            run("spotify", Scripts.spotify, for: .spotify) { [weak self] r in self?.parse(.spotify, r) }
        } else if tracks[.spotify] != nil { set(.spotify, nil) }

        if isRunning(.music) {
            run("music", Scripts.music, for: .music) { [weak self] r in self?.parse(.music, r) }
        } else if tracks[.music] != nil { set(.music, nil) }

        if soundcloudOn { pollBrowsers() }
    }

    private func parse(_ src: Source, _ r: ScriptResult) {
        guard let s = r.string else { return }
        let parts = s.components(separatedBy: "\n")
        guard parts.count >= 7, parts[0] != "stopped" else { set(src, nil); return }
        var t = Track(id: parts[6], title: parts[1], artist: parts[2], album: parts[3],
                      isPlaying: parts[0] == "playing")
        let dur = num(parts[4])
        t.duration = src == .spotify ? dur / 1000 : dur
        t.position = num(parts[5])
        if parts.count > 7, !parts[7].isEmpty { t.artworkURL = parts[7] }
        set(src, t)
    }

    private func pollBrowsers() {
        let running = Scripts.browsers.filter { isRunning(bundle: $0.id) }
        guard !running.isEmpty else { if tracks[.soundcloud] != nil { set(.soundcloud, nil) }; return }
        guard !inFlight.contains("browsers") else { return }
        inFlight.insert("browsers")
        runner.queue.async { [runner] in
            var best: String?
            var denied = false
            for b in running {
                let r = runner.execute(b.script)
                if r.error == -1743 { denied = true }
                guard let title = r.string, !title.isEmpty else { continue }
                if best == nil || title.hasPrefix("▶") { best = title }
                if title.hasPrefix("▶") { break }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self else { return }
                    self.inFlight.remove("browsers")
                    if denied { self.blocked.insert(.soundcloud) } else { self.blocked.remove(.soundcloud) }
                    self.set(.soundcloud, best.map(Self.soundcloudTrack))
                }
            }
        }
    }

    /// SoundCloud puts the playing song in the tab title, e.g. "▶ Song by Artist | Listen online for free on SoundCloud".
    static func soundcloudTrack(_ raw: String) -> Track {
        var s = raw.trimmingCharacters(in: .whitespaces)
        let playing = s.hasPrefix("▶") || s.hasPrefix("►")
        if playing { s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces) }
        if let r = s.range(of: " | ") { s = String(s[..<r.lowerBound]) }
        if s.hasPrefix("Stream ") { s = String(s.dropFirst(7)) }
        var title = s, artist = "SoundCloud"
        if let r = s.range(of: " by ", options: .backwards) {
            title = String(s[..<r.lowerBound]); artist = String(s[r.upperBound...])
        }
        return Track(id: title + artist, title: title, artist: artist, isPlaying: playing)
    }

    private func set(_ src: Source, _ t: Track?) {
        let old = tracks[src]
        if let t, t.isPlaying, old?.isPlaying != true { lastPlaying = src }
        if old != t { tracks[src] = t }
        recompute()
    }

    private func recompute() {
        var a: Source? = preferred
        if a == nil {
            if let l = lastPlaying, tracks[l] != nil { a = l }
            else { a = Source.allCases.first { tracks[$0]?.isPlaying == true } ?? Source.allCases.first { tracks[$0] != nil } }
        }
        if a != active { active = a }
        updateArtwork()
    }

    private func updateArtwork() {
        guard let src = active, let t = tracks[src] else {
            if artworkKey != nil { artworkKey = nil; artwork = nil; accent = .white }
            return
        }
        let key = "\(src.rawValue)|\(t.id)|\(t.title)"
        guard key != artworkKey else { return }
        switch src {
        case .spotify:
            guard let s = t.artworkURL, let url = URL(string: s) else { return }   // wait until the poll brings the URL
            artworkKey = key
            URLSession.shared.dataTask(with: url) { data, _, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        guard let self, self.artworkKey == key, let data, let img = NSImage(data: data) else { return }
                        self.setArtwork(img)
                    }
                }
            }.resume()
        case .music:
            artworkKey = key
            run("music-art", Scripts.musicArtwork, for: .music) { [weak self] r in
                guard let self, self.artworkKey == key else { return }
                if let d = r.data, let img = NSImage(data: d) { self.setArtwork(img) } else { self.artwork = nil; self.accent = src.tint }
            }
        case .soundcloud:
            artworkKey = key
            artwork = nil
            accent = src.tint
        }
    }

    private func setArtwork(_ img: NSImage) {
        withAnimation(.easeInOut(duration: 0.3)) {
            artwork = img
            accent = Color(nsColor: img.vividAverage)
        }
    }

    // MARK: controls

    func togglePlay() {
        guard let s = active, var t = tracks[s] else { return }
        t.position = t.position(at: Date()); t.stamp = Date(); t.isPlaying.toggle()
        tracks[s] = t    // feels instant; the next poll corrects it
        command(s, script: "playpause", remote: .toggle)
    }
    func next() { if let s = active { command(s, script: "next track", remote: .next) } }
    func previous() { if let s = active { command(s, script: "previous track", remote: .previous) } }

    func seek(to seconds: Double) {
        guard let s = active, s.canSeek, var t = tracks[s] else { return }
        t.position = seconds; t.stamp = Date()
        tracks[s] = t
        tell(s, "set player position to \(String(format: "%.1f", seconds))")
    }

    private func command(_ s: Source, script: String, remote: MediaRemote.Command) {
        if s == .soundcloud {
            MediaRemote.send(remote)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.poll() }
        } else {
            tell(s, script)
        }
    }

    private func tell(_ s: Source, _ cmd: String) {
        guard let id = s.bundleID, isRunning(s) else { return }
        run(nil, "tell application id \"\(id)\" to \(cmd)", for: s) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self?.poll() }
        }
    }

    // MARK: apps

    func isInstalled(_ s: Source) -> Bool {
        guard let id = s.bundleID else { return true }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil
    }
    func isRunning(_ s: Source) -> Bool { s.bundleID.map { isRunning(bundle: $0) } ?? false }
    private func isRunning(bundle: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty
    }

    func launch(_ s: Source) {
        if let id = s.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, _ in }
        } else if s == .soundcloud, let url = URL(string: "https://soundcloud.com/discover") {
            NSWorkspace.shared.open(url)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.poll() }
    }

    func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    private func run(_ key: String?, _ source: String, for src: Source, done: @escaping (ScriptResult) -> Void) {
        if let key { guard !inFlight.contains(key) else { return }; inFlight.insert(key) }
        runner.run(source) { [weak self] r in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let key { self.inFlight.remove(key) }
                if r.error == -1743 { self.blocked.insert(src) } else if r.error == 0 { self.blocked.remove(src) }
                done(r)
            }
        }
    }

    private func num(_ s: String) -> Double { Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
}

// MARK: - AppleScript

struct ScriptResult {
    var string: String?
    var data: Data?
    var error: Int
}

/// Runs AppleScript off the main thread, one script at a time.
final class ScriptRunner: @unchecked Sendable {
    let queue = DispatchQueue(label: "ledge.applescript", qos: .userInitiated)
    private var cache: [String: NSAppleScript] = [:]

    /// Call only on `queue`.
    func execute(_ source: String) -> ScriptResult {
        let script: NSAppleScript
        if let s = cache[source] { script = s } else {
            guard let s = NSAppleScript(source: source) else { return ScriptResult(error: -1) }
            cache[source] = s; script = s
        }
        var err: NSDictionary?
        let d = script.executeAndReturnError(&err)
        if let err { return ScriptResult(error: (err[NSAppleScript.errorNumber] as? Int) ?? -1) }
        return ScriptResult(string: d.stringValue, data: d.data, error: 0)
    }

    func run(_ source: String, done: @escaping (ScriptResult) -> Void) {
        queue.async {
            let r = self.execute(source)
            DispatchQueue.main.async { done(r) }
        }
    }
}

enum Scripts {
    static let spotify = """
    tell application id "com.spotify.client"
        if player state is stopped then return "stopped"
        set t to current track
        return (player state as text) & linefeed & (name of t) & linefeed & (artist of t) & linefeed & (album of t) & linefeed & (duration of t) & linefeed & (player position as text) & linefeed & (id of t) & linefeed & (artwork url of t)
    end tell
    """

    static let music = """
    tell application id "com.apple.Music"
        if player state is stopped then return "stopped"
        try
            set t to current track
        on error
            return "stopped"
        end try
        return (player state as text) & linefeed & (name of t) & linefeed & (artist of t) & linefeed & (album of t) & linefeed & (duration of t) & linefeed & (player position as text) & linefeed & (persistent ID of t)
    end tell
    """

    static let musicArtwork = """
    tell application id "com.apple.Music" to get raw data of artwork 1 of current track
    """

    struct Browser { let id: String; let script: String }

    static let browsers: [Browser] = [
        Browser(id: "com.apple.Safari", script: safariTabs),
        Browser(id: "com.google.Chrome", script: chromeTabs("com.google.Chrome")),
        Browser(id: "company.thebrowser.Browser", script: chromeTabs("company.thebrowser.Browser")),
        Browser(id: "com.brave.Browser", script: chromeTabs("com.brave.Browser")),
        Browser(id: "com.microsoft.edgemac", script: chromeTabs("com.microsoft.edgemac")),
    ]

    static func chromeTabs(_ id: String) -> String {
        """
        set found to ""
        tell application id "\(id)"
            repeat with w in windows
                try
                    repeat with t in tabs of w
                        if (URL of t) contains "soundcloud.com" then
                            set n to title of t
                            if n starts with "▶" then return n
                            if found is "" then set found to n
                        end if
                    end repeat
                end try
            end repeat
        end tell
        return found
        """
    }

    static let safariTabs = """
    set found to ""
    tell application id "com.apple.Safari"
        repeat with w in windows
            try
                repeat with t in tabs of w
                    if (URL of t) contains "soundcloud.com" then
                        set n to name of t
                        if n starts with "▶" then return n
                        if found is "" then set found to n
                    end if
                end repeat
            end try
        end repeat
    end tell
    return found
    """
}

// MARK: - MediaRemote (controls whatever is "Now Playing", e.g. SoundCloud in a browser)

enum MediaRemote {
    enum Command: UInt32 { case toggle = 2, next = 4, previous = 5 }

    private typealias SendFn = @convention(c) (UInt32, CFDictionary?) -> DarwinBoolean
    nonisolated(unsafe) private static let sendFn: SendFn? = {
        guard let b = CFBundleCreate(kCFAllocatorDefault, NSURL(fileURLWithPath: "/System/Library/PrivateFrameworks/MediaRemote.framework")),
              let p = CFBundleGetFunctionPointerForName(b, "MRMediaRemoteSendCommand" as CFString) else { return nil }
        return unsafeBitCast(p, to: SendFn.self)
    }()

    static func send(_ c: Command) {
        if let f = sendFn, f(c.rawValue, nil).boolValue { return }
        mediaKey(c)
    }

    /// Fallback: press the keyboard's media key.
    private static func mediaKey(_ c: Command) {
        let key: Int32 = c == .toggle ? 16 : c == .next ? 17 : 18   // NX_KEYTYPE_PLAY / NEXT / PREVIOUS
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
            let data1 = Int((key << 16) | ((down ? 0xa : 0xb) << 8))
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                               windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)?
                .cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

extension NSImage {
    /// The artwork's average colour, brightened so it reads on black.
    var vividAverage: NSColor {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32) else { return .white }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .medium
        draw(in: NSRect(x: 0, y: 0, width: 1, height: 1))
        NSGraphicsContext.restoreGraphicsState()
        guard let c = rep.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB) else { return .white }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return NSColor(hue: h, saturation: min(s * 1.25, 0.9), brightness: max(b, 0.85), alpha: 1)
    }
}
