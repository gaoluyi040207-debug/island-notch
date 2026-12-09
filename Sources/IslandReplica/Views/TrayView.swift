import AppKit
import QuickLookThumbnailing
import SwiftUI

/// Tray section: files parked in the notch. Drop files in, drag them out to any app.
struct TrayView: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject private var tray = TrayStore.shared
    private var targeted: Bool { vm.dropHover == .tray }

    var body: some View {
        Group {
            if tray.files.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 20, weight: .semibold))
                    Text("Files Tray").font(.system(size: 13, weight: .semibold))
                    Text("Drop files or screenshots anywhere on the notch to keep them handy").font(.system(size: 11)).foregroundStyle(Theme.tertiaryText)
                    HStack(spacing: 6) {
                        NookPillButton(title: "Add Files…", system: "plus", height: 22) { TrayStore.choose() }
                        NookPillButton(title: "Paste", system: "doc.on.clipboard", height: 22) { TrayStore.paste() }
                    }
                    .padding(.top, 4)
                }
                .foregroundStyle(.white.opacity(targeted ? 1 : 0.8))
                .frame(maxWidth: .infinity, minHeight: 118)
                .background(dashed)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(tray.files.count) file\(tray.files.count == 1 ? "" : "s")")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.tertiaryText)
                        Text("Drag out · double-click to open")
                            .font(.system(size: 11)).foregroundStyle(Theme.quaternaryText)
                            .lineLimit(1)
                        Spacer()
                        NookPillButton(title: "Add", system: "plus", height: 22) { TrayStore.choose() }
                        NookPillButton(title: "Paste", system: "doc.on.clipboard", height: 22) { TrayStore.paste() }
                        NookPillButton(title: "AirDrop all", system: "dot.radiowaves.left.and.right", height: 22) { TrayStore.airDrop(tray.files) }
                        NookPillButton(title: "Clear", height: 22) { withAnimation(Theme.nookContent) { tray.clear() } }
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(tray.files, id: \.self) { TrayFileView(url: $0) }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .padding(10)
                .frame(minHeight: 118)
                .background(dashed)
            }
        }
        .animation(Theme.nookContent, value: tray.files)
        .padding(.horizontal, 2)
        .padding(.bottom, 6)
        .onAppear { tray.prune() }
    }

    private var dashed: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(Color.white.opacity(targeted ? 0.5 : 0.22), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(targeted ? 0.08 : 0.02)))
            .animation(.easeOut(duration: 0.15), value: targeted)
    }
}

private struct TrayFileView: View {
    let url: URL
    @State private var hover = false
    @Environment(\.displayScale) private var scale
    /// Quick Look thumbnail of the file's contents; nil until generated or when none exists.
    @State private var thumbnail: NSImage?

    var body: some View {
        let key = Self.cacheKey(url)
        VStack(spacing: 4) {
            Image(nsImage: thumbnail ?? Self.cache.object(forKey: key) ?? NSWorkspace.shared.icon(forFile: url.path))
                .resizable().aspectRatio(contentMode: .fit).frame(width: 48, height: 48)
                .task(id: key) { thumbnail = await Self.thumbnail(for: url, key: key, scale: scale) }
            Text(url.lastPathComponent)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Theme.primaryText)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(width: 72)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(hover ? 0.1 : 0)))
        .overlay(alignment: .topTrailing) {
            if hover {
                Button { withAnimation(Theme.nookContent) { TrayStore.shared.remove(url) } } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(.white.opacity(0.75), .black)
                }
                .buttonStyle(NookButtonStyle(role: .plain, shape: .circle, pressScale: 0.8))
                .transition(.scale.combined(with: .opacity))
            }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("AirDrop") { TrayStore.airDrop([url]) }
            Divider()
            Button("Remove from Tray") { withAnimation(Theme.nookContent) { TrayStore.shared.remove(url) } }
        }
        .hapticTap(count: 2) { NSWorkspace.shared.open(url) }
        .help(url.path)
        .transition(.scale(scale: 0.5).combined(with: .opacity))
    }

    /// Asks Quick Look for a real content thumbnail only (not an icon), so files
    /// without a preview keep the generic Finder icon.
    private static func thumbnail(for url: URL, key: NSString, scale: CGFloat) async -> NSImage? {
        if let cached = cache.object(forKey: key) { return cached }
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: 48, height: 48), scale: scale, representationTypes: .thumbnail)
        guard let image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }

    /// Thumbnails survive the notch closing; keyed by path + modification date so edits refresh.
    private static let cache = NSCache<NSString, NSImage>()

    private static func cacheKey(_ url: URL) -> NSString {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return "\(url.path)|\(modified?.timeIntervalSince1970 ?? 0)" as NSString
    }
}

/// Shown while a file is dragged to the notch: park it in the Tray or send it with AirDrop.
/// The zones are visual only: the whole island is the drop target, split down the middle
/// (see `IslandDropDelegate`), so a drop anywhere on the notch lands in one of them.
struct DropZonesView: View {
    @ObservedObject var vm: IslandViewModel

    var body: some View {
        HStack(spacing: 10) {
            DropZone(title: "Tray", detail: "Keep it in the notch", system: "tray.and.arrow.down.fill",
                     targeted: vm.dropHover == .tray)
            DropZone(title: "AirDrop", detail: "Send to a nearby device", system: "dot.radiowaves.left.and.right",
                     targeted: vm.dropHover == .airDrop)
        }
        .frame(height: 104)
        .padding(.bottom, 6)
    }
}

private struct DropZone: View {
    let title: String
    let detail: String
    let system: String
    let targeted: Bool

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: system).font(.system(size: 20, weight: .semibold))
                .scaleEffect(targeted ? 1.15 : 1)
            Text(title).font(.system(size: 12, weight: .semibold))
            Text(detail).font(.system(size: 10.5)).foregroundStyle(Theme.tertiaryText)
        }
        .foregroundStyle(targeted ? Theme.primaryText : Theme.secondaryText)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(targeted ? 0.55 : 0.22), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(targeted ? 0.1 : 0.03)))
        )
        .scaleEffect(targeted ? 1.02 : 1)
        .animation(Theme.nookPress, value: targeted)
    }
}

enum DropZoneKind { case tray, airDrop }

/// File drops anywhere on the island. While the drop zones are showing, the left half is Tray and
/// the right half AirDrop; otherwise (e.g. on the Tray section) everything goes to the Tray.
struct IslandDropDelegate: DropDelegate {
    let vm: IslandViewModel

    private func zone(_ info: DropInfo) -> DropZoneKind {
        vm.fileDragActive && info.location.x >= vm.dropMidX ? .airDrop : .tray
    }

    func validateDrop(info: DropInfo) -> Bool { TrayStore.canAccept(NSPasteboard(name: .drag)) }

    func dropEntered(info: DropInfo) { update(info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        update(info)
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) { vm.dropHover = nil }

    func performDrop(info: DropInfo) -> Bool {
        let target = zone(info)
        vm.dropHover = nil
        // AirDrop-only images go to a temp folder so they don't land in the Tray's own storage.
        let dir = target == .tray ? TrayStore.ownedDir : FileManager.default.temporaryDirectory
        TrayStore.receive(NSPasteboard(name: .drag), into: dir) { urls in
            guard !urls.isEmpty else { vm.fileDragEnded(dropped: false); return }
            switch target {
            case .tray:
                withAnimation(Theme.nookContent) { TrayStore.shared.add(urls) }
                vm.fileDragEnded(dropped: true)
            case .airDrop:
                TrayStore.airDrop(urls)
                vm.fileDragEnded(dropped: false)
            }
        }
        return true
    }

    private func update(_ info: DropInfo) {
        let z = zone(info)
        if vm.dropHover != z { vm.dropHover = z; Haptics.tick() }
    }
}
