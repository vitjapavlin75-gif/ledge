import AppKit
import SwiftUI

/// The notch outline: flares out into the top edge of the screen, rounded at the bottom.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        var p = Path()
        let t = topRadius, b = bottomRadius
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

struct RootView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var media: MediaController
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var day: DayStore
    @ObservedObject var cal: CalendarStore
    let menu: AppMenu

    var body: some View {
        let stage = model.stage
        let live = stage == .closed && (day.focus != nil || media.showsLive)
        let size = model.size(live: live)
        let shape = NotchShape(topRadius: stage == .closed ? Layout.closedTop : 16,
                               bottomRadius: stage == .closed ? Layout.closedBottom : (stage == .peek ? 24 : 30))

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                switch stage {
                case .closed:
                    if live {
                        LiveActivity(media: media, day: day, notchWidth: model.notch.width, height: model.notch.height)
                            .transition(.opacity.animation(.easeOut(duration: 0.2)))
                    }
                case .peek:
                    PeekView(model: model, media: media, day: day, cal: cal)
                        .transition(Self.contentTransition)
                case .full:
                    FullView(model: model, media: media, shelf: shelf, day: day, cal: cal, menu: menu)
                        .transition(Self.contentTransition)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(shape)
            .background(
                shape.fill(Color.black)
                    .shadow(color: .black.opacity(stage == .closed ? 0 : 0.6), radius: 22, y: 10)
            )
            .contentShape(shape)
            .onDrop(of: [.fileURL], isTargeted: $model.dropTargeted) { shelf.accept($0) }
            Spacer(minLength: 0)
        }
        .frame(width: Layout.windowW, height: Layout.windowH)
        .animation(stage == .closed ? .spring(response: 0.34, dampingFraction: 0.9) : .spring(response: 0.42, dampingFraction: 0.74),
                   value: stage)
        .animation(.spring(response: 0.45, dampingFraction: 0.78), value: live)
        .environment(\.colorScheme, .dark)
    }

    static let contentTransition = AnyTransition.asymmetric(
        insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .top))
            .animation(.spring(response: 0.4, dampingFraction: 0.8).delay(0.05)),
        removal: .opacity.animation(.easeIn(duration: 0.08)))
}

// MARK: - closed: a little island around the camera

struct LiveActivity: View {
    @ObservedObject var media: MediaController
    @ObservedObject var day: DayStore
    let notchWidth: CGFloat
    let height: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if let f = day.focus {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        FocusRing(progress: f.progress(at: ctx.date), label: "", size: height - 14, line: 3, dim: f.isPaused)
                    }
                } else {
                    ArtworkView(image: media.artwork, source: media.active, size: height - 10, radius: 6, badge: false)
                }
            }
            .frame(width: Layout.liveWing)
            Spacer(minLength: notchWidth)
            Group {
                if let f = day.focus {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text("\(Int((f.remaining(at: ctx.date) / 60).rounded(.up)))m")
                            .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(f.isPaused ? Color.orange : Color.white)
                    }
                } else {
                    Equalizer(playing: media.showsLive, color: media.accent)
                }
            }
            .frame(width: Layout.liveWing)
        }
        .padding(.horizontal, Layout.closedTop + 2)
        .frame(height: height)
    }
}

struct Equalizer: View {
    var playing: Bool
    var color: Color
    var height: CGFloat = 15
    var bar: CGFloat = 3

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !playing)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: bar * 0.8) {
                ForEach(0..<4, id: \.self) { i in
                    let k = 0.3 + 0.7 * abs(sin(t * (3.1 + Double(i) * 1.7) + Double(i) * 1.3))
                    Capsule().fill(color).frame(width: bar, height: height * (playing ? k : 0.22))
                }
            }
            .frame(height: height)
        }
    }
}

// MARK: - hover: one card with whatever matters right now

struct PeekView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var media: MediaController
    @ObservedObject var day: DayStore
    @ObservedObject var cal: CalendarStore

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: model.notch.height)
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Group {
                    if let f = day.focus { focus(f, ctx.date) }
                    else if let f = day.finished { finished(f) }
                    else if let t = media.track { music(t) }
                    else { idle }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
                .frame(maxHeight: .infinity)
            }
        }
        .frame(width: Layout.peekW, height: model.notch.height + Layout.peekBody)
        .foregroundStyle(.white)
        .contentShape(Rectangle())
        .onTapGesture { model.stage = .full }     // click to see everything
    }

    private func focus(_ f: FocusSession, _ now: Date) -> some View {
        HStack(spacing: 16) {
            FocusRing(progress: f.progress(at: now), label: "\(Int((f.remaining(at: now) / 60).rounded(.up)))", size: 56, dim: f.isPaused)
            VStack(alignment: .leading, spacing: 4) {
                FocusLabel(paused: f.isPaused)
                Text(f.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                ThinBar(value: 1 - f.progress(at: now)).padding(.vertical, 3)
                HStack {
                    Text("\(countdown(f.remaining(at: now))) left · ends \(f.ends(at: now).formatted(date: .omitted, time: .shortened))")
                    Spacer(minLength: 8)
                    if let n = nextUp(day: day, cal: cal) { Text("Next: \(n.title) \(n.time)").lineLimit(1) }
                }
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.5))
            }
            RoundButton(symbol: f.isPaused ? "play.fill" : "pause.fill") { day.togglePause() }
            RoundButton(symbol: "checkmark", filled: true) { day.completeFocus() }
        }
    }

    private func finished(_ f: FocusSession) -> some View {
        HStack(spacing: 16) {
            ZStack {
                FocusRing(progress: 1, label: "", size: 56)
                Image(systemName: "checkmark").font(.system(size: 20, weight: .bold))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Focus done").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.green)
                Text(f.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text("\(Int(f.duration / 60)) minutes. Nice work, take a short break.")
                    .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5))
            }
            Spacer(minLength: 0)
            Button { day.extend(minutes: 5) } label: { Text("+5 min") }.buttonStyle(PillStyle())
            RoundButton(symbol: "checkmark", filled: true) { day.completeFocus() }
                .help(f.taskID == nil ? "Close" : "Tick off the task")
        }
    }

    private func music(_ t: Track) -> some View {
        HStack(spacing: 16) {
            ArtworkView(image: media.artwork, source: media.active, size: 56, radius: 12, badge: false)
                .shadow(color: media.accent.opacity(t.isPlaying ? 0.45 : 0), radius: 10)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: media.active?.symbol ?? "music.note").foregroundStyle(media.active?.tint ?? .white)
                    Text(media.active?.name ?? "")
                    if t.isPlaying { Equalizer(playing: true, color: media.accent, height: 9, bar: 2) }
                }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.white.opacity(0.6))
                Text(t.title.isEmpty ? "Unknown song" : t.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(t.artist).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5)).lineLimit(1)
            }
            Spacer(minLength: 0)
            IconButton(symbol: "backward.fill", size: 13) { media.previous() }
            IconButton(symbol: t.isPlaying ? "pause.fill" : "play.fill", size: 19) { media.togglePlay() }
            IconButton(symbol: "forward.fill", size: 13) { media.next() }
        }
    }

    private var idle: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle().fill(Color.white.opacity(0.08))
                Image(systemName: "checklist").font(.system(size: 20, weight: .medium))
            }
            .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text("Next up").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.white.opacity(0.55))
                Text(nextUp(day: day, cal: cal)?.title ?? day.upcoming.first(where: { !$0.done })?.title ?? "Your day is clear")
                    .font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(day.openCount == 0 ? "Click to add a task or drop files" : "\(day.openCount) to do · click to see them all")
                    .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5))
            }
            Spacer(minLength: 0)
            Button { day.startFocus() } label: { Label("Focus \(day.minutes)m", systemImage: "play.fill") }
                .buttonStyle(PillStyle(tint: .accentBlue))
        }
    }
}

// MARK: - click: everything

struct FullView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var media: MediaController
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var day: DayStore
    @ObservedObject var cal: CalendarStore
    let menu: AppMenu

    var body: some View {
        VStack(spacing: 0) {
            // the strip beside the camera
            HStack(spacing: 8) {
                TabPicker(model: model, shelfCount: shelf.items.count)
                Spacer(minLength: model.notch.width + 30)
                if model.tab == .shelf, !shelf.items.isEmpty {
                    Button { shelf.clear() } label: { Text("Clear") }.buttonStyle(PillStyle())
                }
                NowPlayingPill(media: media, selected: model.tab == .music) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { model.tab = model.tab == .music ? .today : .music }
                }
                Button { menu.show() } label: { Image(systemName: "ellipsis").frame(height: 14) }
                    .buttonStyle(PillStyle())
                    .help("Settings")
            }
            .font(.system(size: 11, weight: .semibold))
            .frame(height: model.notch.height)
            .padding(.horizontal, 34)

            Group {
                switch model.tab {
                case .today:
                    HStack(spacing: 14) {
                        FocusCard(day: day).frame(width: 250)
                        TaskList(day: day, cal: cal, model: model)
                    }
                case .week:
                    WeekView(day: day, cal: cal, model: model)
                case .focus:
                    FocusTab(day: day)
                case .music:
                    MediaCard(media: media).padding(.horizontal, 6)
                case .shelf:
                    ShelfView(shelf: shelf, model: model)
                }
            }
            .transition(.opacity)
            .padding(.horizontal, 30)
            .padding(.top, 10)
            .padding(.bottom, 18)
            .frame(maxHeight: .infinity)
        }
        .frame(width: Layout.fullW, height: Layout.fullH)
        .foregroundStyle(.white)
    }
}

struct TabPicker: View {
    @ObservedObject var model: NotchModel
    let shelfCount: Int
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Tab.picker) { t in
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { model.tab = t }
                } label: {
                    HStack(spacing: 4) {
                        Text(t.rawValue)
                        if t == .shelf, shelfCount > 0 {
                            Text("\(shelfCount)").font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Capsule().fill(Color.white.opacity(0.2)))
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .foregroundStyle(Color.white.opacity(model.tab == t ? 1 : 0.55))
                    .background {
                        if model.tab == t {
                            Capsule().fill(Color.white.opacity(0.16)).matchedGeometryEffect(id: "tab", in: ns)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.white.opacity(0.07)))
    }
}

struct NowPlayingPill: View {
    @ObservedObject var media: MediaController
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let t = media.track {
                    ArtworkView(image: media.artwork, source: media.active, size: 16, radius: 8, badge: false)
                    Text(t.title).lineLimit(1).frame(maxWidth: 110, alignment: .leading)
                    Equalizer(playing: media.showsLive, color: media.accent, height: 10, bar: 2)
                } else {
                    Image(systemName: "music.note")
                    Text("Music")
                }
            }
        }
        .buttonStyle(PillStyle(selected: selected))
        .help("Music")
    }
}

// MARK: - music tab

struct SourceButton: View {
    @ObservedObject var media: MediaController

    var body: some View {
        Button(action: showMenu) {
            HStack(spacing: 5) {
                Image(systemName: media.shownSource?.symbol ?? "music.note")
                    .foregroundStyle(media.shownSource?.tint ?? .white)
                Text(media.preferred?.name ?? (media.active.map { $0.name } ?? "Automatic"))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.6)
            }
            .font(.system(size: 11, weight: .semibold))
        }
        .buttonStyle(PillStyle())
        .help("Choose which app the controls use")
    }

    private func showMenu() {
        let m = NSMenu()
        m.addItem(ClosureItem("Whatever is playing", on: media.preferred == nil) { media.preferred = nil })
        m.addItem(.separator())
        for s in Source.allCases {
            let item = ClosureItem(s.name, on: media.preferred == s) { media.preferred = s }
            item.image = NSImage(systemSymbolName: s.symbol, accessibilityDescription: nil)
            m.addItem(item)
        }
        m.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

struct MediaCard: View {
    @ObservedObject var media: MediaController

    var body: some View {
        HStack(spacing: 18) {
            ArtworkView(image: media.artwork, source: media.shownSource, size: 150, radius: 20, badge: true)
                .shadow(color: media.accent.opacity(media.showsLive ? 0.45 : 0), radius: 16)
                .scaleEffect(media.track?.isPlaying == false ? 0.95 : 1)
                .animation(.spring(response: 0.4, dampingFraction: 0.7), value: media.track?.isPlaying)

            VStack(alignment: .leading, spacing: 0) {
                SourceButton(media: media)
                Spacer(minLength: 8)
                if let src = media.shownSource, media.blocked.contains(src) {
                    Prompt(title: "Ledge needs permission",
                           detail: "Allow it to control \(src == .soundcloud ? "your browser" : src.name) in Privacy & Security → Automation.",
                           button: "Open Settings") { media.openAutomationSettings() }
                } else if let t = media.track, media.preferred == nil || media.preferred == media.active {
                    Text(t.title.isEmpty ? "Unknown song" : t.title)
                        .font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    Text(t.album.isEmpty ? t.artist : "\(t.artist) · \(t.album)")
                        .font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.6)).lineLimit(1)
                        .padding(.top, 2)
                    Spacer(minLength: 8)
                    if t.duration > 0 { ProgressRow(media: media, track: t) }
                    Controls(media: media, playing: t.isPlaying).padding(.top, 4)
                } else {
                    emptyState
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder private var emptyState: some View {
        if let src = media.preferred {
            if src == .soundcloud {
                Prompt(title: "No SoundCloud tab",
                       detail: "Play something on soundcloud.com in Safari, Chrome, Arc, Brave or Edge.",
                       button: "Open SoundCloud") { media.launch(.soundcloud) }
            } else if !media.isInstalled(src) {
                Prompt(title: "\(src.name) isn't installed", detail: "Pick another app from the menu above.", button: nil) {}
            } else if !media.isRunning(src) {
                Prompt(title: "\(src.name) is closed", detail: "Open it and press play.", button: "Open \(src.name)") { media.launch(src) }
            } else {
                Prompt(title: "Nothing playing", detail: "Start a song in \(src.name).", button: nil) {}
            }
        } else {
            Prompt(title: "Nothing playing", detail: "Play a song in Music or Spotify, or pick SoundCloud above.",
                   button: "Open Music") { media.launch(.music) }
        }
    }
}

struct Prompt: View {
    let title: String
    let detail: String
    let button: String?
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(detail).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
            if let button {
                Button(action: action) { Text(button).font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(PillStyle(filled: true))
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Controls: View {
    @ObservedObject var media: MediaController
    let playing: Bool

    var body: some View {
        HStack(spacing: 22) {
            IconButton(symbol: "backward.fill", size: 16) { media.previous() }
            IconButton(symbol: playing ? "pause.fill" : "play.fill", size: 26) { media.togglePlay() }
                .contentTransition(.symbolEffect(.replace))
            IconButton(symbol: "forward.fill", size: 16) { media.next() }
        }
        .frame(maxWidth: .infinity)
    }
}

struct ProgressRow: View {
    @ObservedObject var media: MediaController
    let track: Track
    @State private var scrub: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let pos = scrub ?? track.position(at: ctx.date)
            let frac = track.duration > 0 ? pos / track.duration : 0
            VStack(spacing: 3) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18))
                        Capsule().fill(media.accent).frame(width: max(4, g.size.width * frac))
                    }
                    .frame(height: scrub == nil ? 4 : 6)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            guard media.active?.canSeek == true else { return }
                            scrub = min(max(v.location.x / g.size.width, 0), 1) * track.duration
                        }
                        .onEnded { _ in
                            if let s = scrub { media.seek(to: s) }
                            scrub = nil
                        })
                }
                .frame(height: 10)
                HStack {
                    Text(clock(pos))
                    Spacer()
                    Text("-" + clock(track.duration - pos))
                }
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.45))
            }
        }
        .animation(.easeOut(duration: 0.15), value: scrub == nil)
    }

    private func clock(_ s: Double) -> String {
        let s = max(0, Int(s.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct ArtworkView: View {
    let image: NSImage?
    let source: Source?
    let size: CGFloat
    let radius: CGFloat
    let badge: Bool

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                LinearGradient(colors: [(source?.tint ?? .gray).opacity(0.9), (source?.tint ?? .gray).opacity(0.35)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: source?.symbol ?? "music.note")
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if badge, image != nil, let source {
                Image(systemName: source.symbol)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(source.tint))
                    .overlay(Circle().strokeBorder(Color.black, lineWidth: 2.5))
                    .offset(x: 6, y: 6)
            }
        }
    }
}

// MARK: - buttons

struct IconButton: View {
    let symbol: String
    let size: CGFloat
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: size + 20, height: size + 16)
                .background(Circle().fill(Color.white.opacity(hover ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// Small capsule buttons. `tint` fills it with a colour, `filled` makes it white, `selected` marks a chosen chip.
struct PillStyle: ButtonStyle {
    var filled = false
    var tint: Color? = nil
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let fill: Color = if let tint { tint.opacity(pressed ? 0.7 : 1) }
            else if filled { Color.white.opacity(pressed ? 0.7 : 0.9) }
            else { Color.white.opacity(pressed ? 0.22 : (selected ? 0.24 : 0.1)) }
        return configuration.label
            .font(.system(size: 11, weight: .semibold))
            .labelStyle(PillLabel())
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(filled ? Color.black : Color.white.opacity(tint != nil || selected ? 1 : 0.85))
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
            .scaleEffect(pressed ? 0.95 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: pressed)
    }
}

struct PillLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 9, weight: .bold))
            configuration.title
        }
    }
}
