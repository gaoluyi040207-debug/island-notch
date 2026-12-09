import AppKit
import SwiftUI

/// Clipboard section: everything you've copied, newest first. Click an entry to copy it again,
/// pin the ones you reuse, search or filter by kind.
struct ClipboardView: View {
    @ObservedObject private var store = ClipboardStore.shared
    @State private var query = ""
    @State private var filter: Filter = .all
    @FocusState private var searching: Bool

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", text = "Text", links = "Links", images = "Images", files = "Files", pinned = "Pinned"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .all: return "square.stack"
            case .text: return "text.alignleft"
            case .links: return "link"
            case .images: return "photo"
            case .files: return "doc"
            case .pinned: return "pin.fill"
            }
        }
        func matches(_ i: ClipItem) -> Bool {
            switch self {
            case .all: return true
            case .text: return i.kind == .text
            case .links: return i.kind == .link
            case .images: return i.kind == .image
            case .files: return i.kind == .file
            case .pinned: return i.pinned
            }
        }
    }

    private var shown: [ClipItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = store.items.filter { filter.matches($0) && (q.isEmpty || ($0.text ?? "").lowercased().contains(q)
                                                               || ($0.sourceName ?? "").lowercased().contains(q)) }
        // Pinned first, then newest.
        return list.filter(\.pinned) + list.filter { !$0.pinned }
    }

    var body: some View {
        Group {
            if !store.enabled {
                OnboardingCard { store.setEnabled(true) }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    toolbar
                    if store.accessDenied { blockedNotice }
                    list
                }
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 6)
        .animation(Theme.nookContent, value: store.enabled)
    }

    // MARK: toolbar

    private var toolbar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.tertiaryText)
                TextField("Search", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searching)
                    .onExitCommand { query = ""; searching = false }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.tertiaryText)
                    }
                    .buttonStyle(NookButtonStyle(role: .plain, shape: .circle, pressScale: 0.8))
                }
            }
            .padding(.horizontal, 9)
            .frame(width: 170, height: 26)
            .nookField()
            .contentShape(Rectangle())
            .onTapGesture {
                // Typing needs the non-activating notch panel to be key; it hands focus back on close.
                NSApp.windows.first { $0 is NotchPanel }?.makeKey()
                DispatchQueue.main.async { searching = true }
            }

            NookSegmented(options: Filter.allCases, selection: filter,
                          onSelect: { f in withAnimation(Theme.nookContent) { filter = f } }) { f, on in
                HStack(spacing: 4) {
                    Image(systemName: f.icon).font(.system(size: 10, weight: .semibold))
                    if on { Text(f.rawValue).font(.system(size: 11.5, weight: .semibold)).fixedSize() }
                }
                .help(f.rawValue)
            }
            Spacer(minLength: 0)
            NookIconButton(system: store.paused ? "play.fill" : "pause.fill", size: 26, iconSize: 10,
                           tint: store.paused ? Theme.focusOrange : .white) { store.paused.toggle() }
                .help(store.paused ? "Resume saving what you copy" : "Pause: stop saving what you copy for now")
            NookPillButton(title: "Clear", height: 26) { withAnimation(Theme.nookContent) { store.clearUnpinned() } }
                .help("Remove everything except pinned items")
        }
    }

    private var blockedNotice: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised.fill").foregroundStyle(Theme.alertBright)
            Text("macOS is blocking Island from reading the clipboard.").foregroundStyle(Theme.primaryText)
            Spacer(minLength: 4)
            NookPillButton(title: "Open Settings", tint: Theme.alertBright, height: 22) { ClipboardStore.openPrivacySettings() }
        }
        .font(.system(size: 11.5, weight: .medium))
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.alert.opacity(0.14)))
    }

    // MARK: list

    @ViewBuilder private var list: some View {
        let items = shown
        if items.isEmpty {
            VStack(spacing: 5) {
                Image(systemName: emptyIcon).font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                Text(emptyTitle).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.primaryText)
                Text(emptyDetail).font(.system(size: 11)).foregroundStyle(Theme.tertiaryText)
            }
            .frame(maxWidth: .infinity, minHeight: 110)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    ForEach(items) { ClipRow(item: $0, copied: store.lastCopied == $0.id) }
                }
            }
            .frame(height: min(CGFloat(items.count) * 50, 300))
            .animation(Theme.nookContent, value: items.map(\.id))
        }
    }

    private var emptyIcon: String { query.isEmpty ? (store.paused ? "pause.circle" : "doc.on.clipboard") : "magnifyingglass" }
    private var emptyTitle: String {
        if !query.isEmpty { return "No matches" }
        if store.paused { return "Paused" }
        return filter == .all ? "Nothing copied yet" : "No \(filter.rawValue.lowercased()) yet"
    }
    private var emptyDetail: String {
        if !query.isEmpty { return "Try a different word" }
        if store.paused { return "Press ▶ to keep saving what you copy" }
        return filter == .pinned ? "Pin an item to keep it at the top" : "Copy something with ⌘C and it shows up here"
    }
}

// MARK: - Row

private struct ClipRow: View {
    let item: ClipItem
    let copied: Bool
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            thumbnail
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: item.kind == .link ? .medium : .regular))
                    .foregroundStyle(item.kind == .link ? Theme.workBright : Theme.primaryText)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if let id = item.sourceBundleId, let icon = Self.appIcon(id) {
                        Image(nsImage: icon).resizable().frame(width: 12, height: 12)
                    }
                    Text(detail).lineLimit(1)
                }
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.tertiaryText)
            }
            Spacer(minLength: 6)
            if copied {
                Label("Copied", systemImage: "checkmark").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.idleBright)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            } else if hover || item.pinned {
                HStack(spacing: 2) {
                    rowButton(item.pinned ? "pin.fill" : "pin", tint: item.pinned ? Theme.focusOrange : .white,
                              help: item.pinned ? "Unpin" : "Pin to keep it at the top") {
                        withAnimation(Theme.nookContent) { ClipboardStore.shared.togglePin(item) }
                    }
                    if hover {
                        rowButton("trash", tint: .white, help: "Remove from history") {
                            withAnimation(Theme.nookContent) { ClipboardStore.shared.remove(item) }
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 48)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(hover ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
        .hapticTap { withAnimation(Theme.nookPress) { ClipboardStore.shared.copy(item) } }
        .help("Click to copy, then paste with ⌘V")
        .contextMenu {
            Button("Copy") { ClipboardStore.shared.copy(item) }
            if item.kind == .link, let t = item.text, let url = URL(string: t.trimmingCharacters(in: .whitespacesAndNewlines)) {
                Button("Open Link") { NSWorkspace.shared.open(url) }
            }
            if item.kind == .file, let first = item.filePaths?.first {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: first)]) }
            }
            Button(item.pinned ? "Unpin" : "Pin") { ClipboardStore.shared.togglePin(item) }
            Divider()
            Button("Remove") { ClipboardStore.shared.remove(item) }
        }
        .animation(Theme.nookPress, value: copied)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    @ViewBuilder private var thumbnail: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08))
            switch item.kind {
            case .image:
                if let img = ClipboardStore.shared.image(for: item) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "photo").foregroundStyle(Theme.tertiaryText)
                }
            case .file:
                if let p = item.filePaths?.first {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable().padding(3)
                }
            case .link:
                Image(systemName: "link").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.workBright)
            case .text:
                Image(systemName: "text.alignleft").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondaryText)
            }
        }
        .frame(width: 34, height: 34)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var title: String {
        switch item.kind {
        case .image: return "Image"
        case .file:
            let names = (item.filePaths ?? []).map { ($0 as NSString).lastPathComponent }
            return names.count > 1 ? "\(names[0]) and \(names.count - 1) more" : (names.first ?? "File")
        case .text, .link:
            return (item.text ?? "").replacingOccurrences(of: "\n", with: " ⏎ ").trimmingCharacters(in: .whitespaces)
        }
    }

    private var detail: String {
        var parts: [String] = []
        if let s = item.sourceName { parts.append(s) }
        parts.append(Self.ago(item.date))
        switch item.kind {
        case .image: if let w = item.imageWidth, let h = item.imageHeight { parts.append("\(w) × \(h)") }
        case .link: if let t = item.text, let host = URL(string: t.trimmingCharacters(in: .whitespacesAndNewlines))?.host { parts.append(host) }
        case .text:
            let n = item.text?.count ?? 0
            let lines = item.text?.split(whereSeparator: \.isNewline).count ?? 1
            parts.append(lines > 1 ? "\(lines) lines" : "\(n) characters")
        case .file: if let n = item.filePaths?.count, n > 1 { parts.append("\(n) files") }
        }
        return parts.joined(separator: " · ")
    }

    private func rowButton(_ system: String, tint: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint.opacity(0.85))
                .frame(width: 24, height: 24)
        }
        .buttonStyle(NookButtonStyle(role: .plain, shape: .circle, pressScale: 0.85))
        .help(help)
    }

    private static var iconCache: [String: NSImage] = [:]
    static func appIcon(_ bundleId: String) -> NSImage? {
        if let i = iconCache[bundleId] { return i }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        iconCache[bundleId] = icon
        return icon
    }

    static func ago(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86400 { return "\(s / 3600)h ago" }
        return "\(s / 86400)d ago"
    }
}

// MARK: - First run

private struct OnboardingCard: View {
    var onEnable: () -> Void
    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: "doc.on.clipboard.fill").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.primaryText)
            Text("Clipboard history").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.primaryText)
            Text("Keep everything you copy (text, links, images and files) and copy it again with one click.")
                .font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
            Text("History stays on this Mac. Passwords from password managers are never saved. macOS will ask once whether Island may read the clipboard; choose Allow.")
                .font(.system(size: 10.5)).foregroundStyle(Theme.tertiaryText).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            NookPillButton(title: "Turn On Clipboard History", system: "checkmark", tint: Theme.focusOrange, prominent: true) { onEnable() }
                .padding(.top, 3)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, minHeight: 150)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.02)))
        )
    }
}
