import SwiftUI

struct TransportBar: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        HStack(spacing: 14) {
            Text(Timecode.string(for: player.currentTime, fps: player.frameRate))
                .font(.system(.body, design: .monospaced))
                .frame(minWidth: 110, alignment: .leading)
                .help("Current position")
            if player.shuttleRate != 0, player.shuttleRate != 1 {
                Text(shuttleLabel)
                    .font(.system(.callout, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .help("Shuttle speed (J, K, L)")
            }

            Spacer()

            Button { player.goToStart() } label: { Image(systemName: "backward.end.fill") }
                .help("Go to start")
            Button { player.step(frames: -1) } label: { Image(systemName: "backward.frame.fill") }
                .help("Previous frame (←)")
            Button { player.togglePlayback() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .frame(width: 28)
            }
            .help(player.isPlaying ? "Pause (Space)" : "Play (Space)")
            Button { player.step(frames: 1) } label: { Image(systemName: "forward.frame.fill") }
                .help("Next frame (→)")
            Button { player.goToEnd() } label: { Image(systemName: "forward.end.fill") }
                .help("Go to end")

            Spacer()

            Text(Timecode.string(for: player.duration, fps: player.frameRate))
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(minWidth: 110, alignment: .trailing)
                .help("Duration")
        }
        .buttonStyle(.borderless)
        .disabled(!player.hasItem)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var shuttleLabel: String {
        let rate = player.shuttleRate
        return (rate < 0 ? "◀ " : "▶ ") + "\(Int(abs(rate)))×"
    }
}
