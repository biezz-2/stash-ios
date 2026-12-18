import StashKit
import SwiftUI

/// Android's queue: what plays, then what's next. Tap to jump, hold to move, swipe to remove.
struct QueueSheet: View {
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let next = Array(player.queue.upNext)
        VStack(spacing: 0) {
            HStack {
                Text("Queue").stashFont(.title).accessibilityAddTraits(.isHeader)
                Spacer()
                IconButton("xmark", "Close", size: 16) { dismiss() }
            }
            .padding(.leading, 20)
            .padding(.trailing, 8)
            .padding(.top, 12)
            List {
                if let now = player.queue.current {
                    HStack(spacing: 12) {
                        SongText(track: now.track, isCurrent: true)
                        Image(systemName: "waveform").foregroundStyle(album.ink).accessibilityLabel("Now playing")
                    }
                    .songRow()
                }
                Section {
                    ForEach(next) { entry in
                        Button { player.jump(to: entry.id) } label: { SongText(track: entry.track, isCurrent: false) }
                            .songRow()
                            .swipeActions { Button("Remove", role: .destructive) { player.removeFromQueue(entry.id) } }
                    }
                    .onMove { from, to in
                        // A list counts the place before the row is taken out.
                        if let from = from.first { player.moveUpNext(from: from, to: to > from ? to - 1 : to) }
                    }
                } header: {
                    Text(next.isEmpty ? "No upcoming tracks" : "Up Next")
                        .stashFont(.titleSmall)
                        .foregroundStyle(Color(palette.textSecondary))
                        .textCase(nil)
                        .padding(.vertical, 4)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .background(Color(palette.surface).ignoresSafeArea())
        .presentationDetents([.large, .medium])
        .presentationDragIndicator(.visible)
    }
}
