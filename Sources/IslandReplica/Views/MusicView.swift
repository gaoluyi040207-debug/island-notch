import SwiftUI

/// Music section: the full player — artwork, title, live bars, progress and transport controls.
struct MusicView: View {
    @ObservedObject private var np = NowPlaying.shared

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                AlbumArtView(image: np.artwork, source: np.track?.source, size: 56, corner: 13)
                VStack(alignment: .leading, spacing: 3) {
                    Text(np.track?.title ?? (np.permissionDenied ? "Music access needed" : "Nothing playing"))
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(np.track.map { $0.artist.isEmpty ? $0.album : $0.artist }
                         ?? (np.permissionDenied ? "Allow Island in Privacy & Security → Automation" : "Play something in Music or Spotify"))
                        .font(.system(size: 12)).foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
                Spacer(minLength: 8)
                MusicBars(playing: np.track?.playing == true, color: ArtTint.color(of: np.artwork), barWidth: 3, height: 18)
                    .opacity(np.track == nil ? 0.3 : 1)
            }
            if let t = np.track {
                ProgressRow(track: t)
            }
            GlassGroup(spacing: 10) { HStack(spacing: 0) {
                NookIconButton(system: "music.note.list", size: 32, iconSize: 13, tint: .white.opacity(0.6)) { np.openPlayer() }
                    .help("Open \(np.track?.source.name ?? "player")")
                Spacer()
                NookIconButton(system: "backward.fill", size: 38, iconSize: 17) { np.previous() }
                NookIconButton(system: np.track?.playing == true ? "pause.fill" : "play.fill", size: 44, iconSize: 19,
                               circled: true) { np.playPause() }
                    .padding(.horizontal, 10)
                NookIconButton(system: "forward.fill", size: 38, iconSize: 17) { np.next() }
                Spacer()
                NookIconButton(system: "arrow.clockwise", size: 32, iconSize: 12, tint: .white.opacity(0.6)) { np.refresh() }
                    .help("Refresh")
            } }
            .disabled(np.track == nil)
            .opacity(np.track == nil ? 0.4 : 1)
        }
        .padding(.horizontal, 6)
        .padding(.top, 2)
        .padding(.bottom, 6)
        .onAppear { np.refresh() }
    }
}

private struct ProgressRow: View {
    let track: NowPlaying.Track

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let elapsed = track.elapsed(at: ctx.date)
            let frac = track.duration > 0 ? elapsed / track.duration : 0
            HStack(spacing: 8) {
                Text(TimeFormat.clock(elapsed)).frame(width: 38, alignment: .leading)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.14))
                        Capsule().fill(Color.white.opacity(0.85)).frame(width: max(4, g.size.width * frac))
                    }
                }
                .frame(height: 4)
                Text("-" + TimeFormat.clock(max(0, track.duration - elapsed))).frame(width: 42, alignment: .trailing)
            }
            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            .foregroundStyle(Theme.tertiaryText)
        }
    }
}
