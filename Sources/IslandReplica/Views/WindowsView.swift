import SwiftUI

/// The Windows section: pick how a display is divided into zones, then drag any window by its
/// title bar onto a zone to snap it there. A live map shows what's placed where.
struct WindowsView: View {
    @ObservedObject private var wm = WindowManager.shared

    static let accent = Theme.breakBlue

    var body: some View {
        Group {
            if wm.trusted {
                VStack(spacing: 10) {
                    header
                    HStack(spacing: 8) {
                        ForEach(Array(ZoneLayout.allCases.enumerated()), id: \.element) { i, l in
                            ZoneCard(layout: l, index: i + 1, selected: wm.layout == l) {
                                withAnimation(Theme.nookContent) { wm.choose(l) }
                            }
                        }
                    }
                    HStack(alignment: .top, spacing: 8) {
                        DisplayMapCard(wm: wm).frame(width: 280)
                        SettingsCard(wm: wm)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                AccessPrompt { wm.requestAccess() }
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 4)
        .animation(Theme.nookContent, value: wm.trusted)
        .onAppear { wm.attach() }
        .onDisappear { wm.detach() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: wm.snapping ? "rectangle.dashed" : "rectangle.slash")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(wm.snapping ? Self.accent : Theme.tertiaryText)
            Text(status)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text("Snap to zones").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.secondaryText)
            NookSwitch(isOn: $wm.snapping, tint: Self.accent, label: "Snap to zones")
                .help("Show zones while you drag a window, and snap it into the one you drop it on")
        }
        .padding(.leading, 12).padding(.trailing, 5)
        .frame(height: 30)
        .glassSurface(Capsule(), tint: wm.snapping ? Self.accent.opacity(0.18) : nil,
                      fallback: wm.snapping ? Self.accent.opacity(0.12) : Theme.tile)
        .animation(Theme.nookContent, value: wm.snapping)
    }

    private var status: String {
        guard wm.snapping else { return "Snapping is off. Windows move freely." }
        if wm.apps.isEmpty, let app = wm.fullScreenApps.first { return "\(app) is full screen, so there's nothing to snap here" }
        return "Drag a window by its title bar onto a zone. Hold ⌥ to move it freely."
    }
}

// MARK: - Zone layout card

private struct ZoneCard: View {
    let layout: ZoneLayout
    let index: Int
    let selected: Bool
    let action: () -> Void
    @Environment(\.islandTheme) private var theme

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ZonePreview(layout: layout, active: selected).frame(height: 54)
                HStack(spacing: 2) {
                    Text(layout.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.primaryText).lineLimit(1)
                    Spacer(minLength: 0)
                    Text("\(index)").font(.system(size: 9.5, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.quaternaryText)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .glassSurface(RoundedRectangle(cornerRadius: 14, style: .continuous),
                          tint: selected ? WindowsView.accent.opacity(0.3) : nil,
                          fallback: selected ? WindowsView.accent.opacity(0.16) : Theme.tile)
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(WindowsView.accent.opacity(selected ? (theme == .glass ? 0.5 : 0.7) : 0), lineWidth: 1.5)
            }
        }
        .buttonStyle(NookButtonStyle(role: .plain, shape: .rounded(14), pressScale: 0.96))
        .help("\(layout.detail) (⌃⌥⌘\(index))")
        .accessibilityLabel("\(layout.title) zones")
        .accessibilityHint(layout.detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The layout's zones on a small display, numbered like the drag overlay. Uses the same math
/// windows snap to, so what you see is what you get.
struct ZonePreview: View {
    var layout: ZoneLayout
    var active: Bool
    /// Zone → apps placed there (the live map); nil for plain previews.
    var placed: [Int: [String]]? = nil
    var numberSize: CGFloat = 10

    var body: some View {
        GeometryReader { g in
            let pad: CGFloat = placed == nil ? 3 : 6
            let zones = layout.zones(in: CGRect(origin: .zero, size: g.size).insetBy(dx: pad, dy: pad), gap: pad)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: placed == nil ? 7 : 10, style: .continuous).fill(Color.black.opacity(0.25))
                ForEach(zones.indices, id: \.self) { i in
                    let z = zones[i]
                    let apps = placed?[i] ?? []
                    ZStack {
                        RoundedRectangle(cornerRadius: placed == nil ? 4 : 7, style: .continuous)
                            .fill(active ? WindowsView.accent.opacity(apps.isEmpty ? 0.28 : 0.45) : Color.white.opacity(0.16))
                        RoundedRectangle(cornerRadius: placed == nil ? 4 : 7, style: .continuous)
                            .strokeBorder(.white.opacity(active ? 0.55 : 0.3), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        if apps.isEmpty {
                            Text("\(i + 1)").font(.system(size: numberSize, weight: .bold, design: .rounded))
                                .foregroundStyle(.white.opacity(active ? 0.9 : 0.5))
                        } else {
                            HStack(spacing: -6) {
                                ForEach(apps.prefix(3), id: \.self) { id in AppIconView(bundleID: id).frame(width: 26, height: 26) }
                            }
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                        }
                    }
                    .frame(width: z.width, height: z.height)
                    .offset(x: z.minX, y: z.minY)
                }
            }
        }
        .animation(Theme.nookContent, value: active)
        .animation(Theme.nookContent, value: layout)
        .animation(Theme.nookContent, value: placed)
    }
}

private struct AppIconView: View {
    let bundleID: String
    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
                .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
        } else {
            Image(systemName: "macwindow").foregroundStyle(.white)
        }
    }
}

// MARK: - Live map

private struct DisplayMapCard: View {
    @ObservedObject var wm: WindowManager

    var body: some View {
        NookTile(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("This display").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                    Spacer()
                    Text(placedText).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.tertiaryText)
                }
                ZonePreview(layout: wm.layout, active: wm.snapping, placed: wm.placed, numberSize: 14)
                    .aspectRatio(aspect, contentMode: .fit)
                    .opacity(wm.snapping ? 1 : 0.6)
            }
        }
    }

    private var aspect: CGFloat {
        guard let s = WindowManager.screenRects().first, s.height > 0 else { return 16 / 10 }
        return s.width / s.height
    }

    private var placedText: String {
        let n = wm.placed.values.reduce(0) { $0 + $1.count }
        return n == 0 ? "Nothing placed yet" : "\(n) app\(n == 1 ? "" : "s") placed"
    }
}

// MARK: - Settings

private struct SettingsCard: View {
    @ObservedObject var wm: WindowManager

    var body: some View {
        NookTile(padding: 11) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Spacing").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                    Spacer(minLength: 4)
                    NookSegmented(options: [0.0, 4, 8, 16], selection: wm.gap, tint: { _ in WindowsView.accent }, height: 24, expand: true,
                                  onSelect: { wm.gap = $0 }) { v, _ in
                        Text(["Off", "S", "M", "L"][[0.0, 4, 8, 16].firstIndex(of: v) ?? 0])
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .frame(width: 180)
                }
                .help("Space between zones and around the screen edges")
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Snap these apps").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                        Spacer()
                        Text("Click to leave one alone").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.quaternaryText)
                    }
                    if wm.apps.isEmpty {
                        Text("Open some windows and they'll show up here.")
                            .font(.system(size: 11.5)).foregroundStyle(Theme.tertiaryText)
                            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 6)], alignment: .leading, spacing: 6) {
                            ForEach(wm.apps) { app in
                                AppChip(app: app, on: !wm.excluded.contains(app.id)) { wm.setSnapping($0, for: app.id) }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(Theme.nookContent, value: wm.apps)
        .animation(Theme.nookContent, value: wm.excluded)
    }
}

private struct AppChip: View {
    let app: WindowManager.AppInfo
    let on: Bool
    let toggle: (Bool) -> Void

    var body: some View {
        Button { toggle(!on) } label: {
            HStack(spacing: 6) {
                Group {
                    if let icon = app.icon { Image(nsImage: icon).resizable() } else { Image(systemName: "app.dashed") }
                }
                .frame(width: 16, height: 16)
                .saturation(on ? 1 : 0)
                Text(app.name).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                Spacer(minLength: 2)
                Image(systemName: on ? "checkmark" : "pin.slash")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(on ? WindowsView.accent : Theme.tertiaryText)
                    .contentTransition(.symbolEffect(.replace))
            }
            .opacity(on ? 1 : 0.55)
            .padding(.horizontal, 8)
            .frame(height: 26)
        }
        .buttonStyle(NookButtonStyle(role: on ? .secondary : .subtle, shape: .capsule))
        .help(on ? "\(app.name) snaps to zones. Click to let it move freely." : "\(app.name) moves freely. Click to snap it to zones.")
        .accessibilityLabel(app.name)
        .accessibilityValue(on ? "Snaps to zones" : "Moves freely")
    }
}

// MARK: - Permission

private struct AccessPrompt: View {
    let action: () -> Void

    var body: some View {
        HStack(spacing: 22) {
            HStack(spacing: 8) {
                ForEach([ZoneLayout.mainStack, .quarters], id: \.self) { l in
                    ZonePreview(layout: l, active: true).frame(width: 96, height: 62)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Let Island snap your windows into zones").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                Text("Allow Island in Privacy & Security → Accessibility. It only moves and resizes windows; it never reads what's in them.")
                    .font(.system(size: 12)).foregroundStyle(Theme.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
                NookPillButton(title: "Allow Accessibility Access", system: "lock.open.fill", tint: WindowsView.accent, action: action)
                    .padding(.top, 2)
            }
            .frame(maxWidth: 380, alignment: .leading)
        }
        .frame(maxWidth: .infinity, minHeight: 130)
    }
}
