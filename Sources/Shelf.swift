import AppKit
import SwiftUI
import QuickLookThumbnailing

struct ShelfItem: Identifiable, Equatable {
    let path: String
    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }
}

/// Files dropped on the notch. Only the file's location is kept; nothing is copied or moved.
@MainActor
final class ShelfStore: ObservableObject {
    @Published private(set) var items: [ShelfItem]
    @Published private(set) var thumbs: [String: NSImage] = [:]

    init() {
        items = (UserDefaults.standard.stringArray(forKey: "shelf") ?? []).map(ShelfItem.init)
        prune()
    }

    func add(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard !items.contains(where: { $0.path == path }) else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { items.append(ShelfItem(path: path)) }
        save()
        thumbnail(for: path)
    }

    func remove(_ item: ShelfItem) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { items.removeAll { $0 == item } }
        thumbs[item.path] = nil
        save()
    }

    func clear() {
        withAnimation(.easeOut(duration: 0.2)) { items.removeAll() }
        thumbs.removeAll()
        save()
    }

    /// Drop anything whose file was moved or deleted since.
    func prune() {
        let kept = items.filter { FileManager.default.fileExists(atPath: $0.path) }
        if kept != items { items = kept; save() }
        for i in items where thumbs[i.path] == nil { thumbnail(for: i.path) }
    }

    /// Handles a drop of Finder files. Returns false if nothing in it was a file.
    func accept(_ providers: [NSItemProvider], then: (([URL]) -> Void)? = nil) -> Bool {
        let fileProviders = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !fileProviders.isEmpty else { return false }
        var urls: [URL] = []
        let group = DispatchGroup()
        for p in fileProviders {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                DispatchQueue.main.async {
                    if let url, url.isFileURL { urls.append(url) }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated {
                if let then { then(urls) } else { urls.forEach(self.add) }
            }
        }
        return true
    }

    func open(_ item: ShelfItem) { NSWorkspace.shared.open(item.url) }
    func reveal(_ item: ShelfItem) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }

    func airDrop(_ urls: [URL]) {
        guard !urls.isEmpty, let svc = NSSharingService(named: .sendViaAirDrop) else { return }
        NSApp.activate(ignoringOtherApps: true)   // so the AirDrop sheet comes to the front
        svc.perform(withItems: urls)
    }

    func icon(for item: ShelfItem) -> NSImage {
        thumbs[item.path] ?? NSWorkspace.shared.icon(forFile: item.path)
    }

    private func save() { UserDefaults.standard.set(items.map(\.path), forKey: "shelf") }

    private func thumbnail(for path: String) {
        let req = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: 48, height: 48),
                                               scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            guard let img = rep?.nsImage else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.thumbs[path] = img } }
        }
    }
}

// MARK: - views

struct ShelfView: View {
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var model: NotchModel

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white.opacity(model.dropTargeted ? 0.13 : 0.06))
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .foregroundStyle(Color.white.opacity(model.dropTargeted ? 0.7 : (shelf.items.isEmpty ? 0.22 : 0)))
                if shelf.items.isEmpty {
                    VStack(spacing: 7) {
                        Image(systemName: model.dropTargeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                            .font(.system(size: 22, weight: .medium))
                            .symbolEffect(.bounce, value: model.dropTargeted)
                        Text(model.dropTargeted ? "Let go to keep it here" : "Drop files here")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(Color.white.opacity(0.55))
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(shelf.items) { item in
                                FileTile(item: item, shelf: shelf, model: model)
                                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                }
            }
            .scaleEffect(model.dropTargeted ? 1.02 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: model.dropTargeted)

            AirDropTile(shelf: shelf)
                .frame(width: 66)
        }
    }
}

struct FileTile: View {
    let item: ShelfItem
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var model: NotchModel
    @State private var hover = false

    var body: some View {
        VStack(spacing: 5) {
            Image(nsImage: shelf.icon(for: item))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 46, height: 46)
                .shadow(color: .black.opacity(0.4), radius: 3, y: 2)
            Text(item.name)
                .font(.system(size: 10))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .foregroundStyle(Color.white.opacity(0.85))
                .frame(width: 66, height: 26, alignment: .top)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 2)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(hover ? 0.1 : 0)))
        .overlay(alignment: .topTrailing) {
            if hover {
                Button { shelf.remove(item) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color(white: 0.3))
                }
                .buttonStyle(.plain)
                .offset(x: 2, y: -2)
                .help("Remove from shelf")
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { shelf.open(item) }
        .onDrag {
            model.draggingOut = true
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: item.path, isDirectory: &isDir)
            if !isDir.boolValue, let p = NSItemProvider(contentsOf: item.url) { return p }
            return NSItemProvider(object: item.url as NSURL)
        }
        .contextMenu {
            Button("Open") { shelf.open(item) }
            Button("Show in Finder") { shelf.reveal(item) }
            Button("Send with AirDrop") { shelf.airDrop([item.url]) }
            Divider()
            Button("Remove from Shelf") { shelf.remove(item) }
        }
        .help(item.path)
    }
}

struct AirDropTile: View {
    @ObservedObject var shelf: ShelfStore
    @State private var targeted = false
    @State private var hover = false

    var body: some View {
        VStack(spacing: 7) {
            Group {
                if let img = NSSharingService(named: .sendViaAirDrop)?.image {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "dot.radiowaves.up.forward").font(.system(size: 22))
                }
            }
            .frame(width: 30, height: 30)
            Text("AirDrop")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(targeted ? Color.blue.opacity(0.45) : Color.white.opacity(hover ? 0.1 : 0.06))
        )
        .scaleEffect(targeted ? 1.06 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.65), value: targeted)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { shelf.airDrop(shelf.items.map(\.url)) }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            shelf.accept(providers) { urls in shelf.airDrop(urls) }
        }
        .help(shelf.items.isEmpty ? "Drop a file here to AirDrop it" : "Drop a file here, or click to AirDrop everything on the shelf")
    }
}
