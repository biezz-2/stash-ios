import StashKit
import SwiftUI

/// Settings › Audio & Quality: what downloads are (Android's SettingsAudioQualityScreen, the part an iPhone has so far).
struct AudioQualityPage: View {
    @Environment(DownloadSettings.self) private var settings
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var sheet = UserDefaults.standard.string(forKey: "sheet").flatMap(Sheet.init)

    private enum Sheet: String, Identifiable {
        case quality, flac
        var id: Self { self }
    }

    var body: some View {
        @Bindable var settings = settings
        let choice = settings.choice
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                IconButton("chevron.left", "Back", size: 19) { dismiss() }
                Text("Audio & Quality").stashFont(.title).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Downloads")
                        .textCase(.uppercase)
                        .stashFont(.section)
                        .kerning(1)
                        .foregroundStyle(album.ink)
                        .padding(.horizontal, 4)
                        .padding(.top, 18)
                        .padding(.bottom, 8)
                        .accessibilityAddTraits(.isHeader)
                    VStack(spacing: 0) {
                        value("Download quality", Self.name(choice.quality)) { sheet = .quality }
                        if choice.quality == .lossless {
                            line
                            value("FLAC quality", choice.hiRes ? "Hi-Res" : "CD") { sheet = .flac }
                            line
                            toggle("Tidal AAC when no FLAC", "Tidal's 320 kbps AAC when there's no FLAC", $settings.choice.aacWhenNoFlac)
                        }
                        if choice.quality != .youtube {
                            line
                            toggle("Lossy fallback", choice.quality == .aac ? "YouTube, when Tidal has no AAC" : "YouTube, when there's no lossless match",
                                   $settings.choice.youtubeFallback)
                        }
                    }
                    .glassCard()
                    if choice.quality != .youtube, let today = settings.today() {
                        Text(today).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).padding(.horizontal, 4).padding(.top, 10)
                    }
                }
                .padding(.horizontal, 16)
            }
            .clearsChrome()
        }
        .background(Color(palette.background).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task { await settings.askAllowance() }
        .sheet(item: $sheet) { which in
            Group {
                switch which {
                case .quality:
                    ChoiceSheet(title: "Download quality", choices: [
                        .init(DownloadChoice.Quality.lossless, Self.name(.lossless), "Best quality, largest files."),
                        .init(.aac, Self.name(.aac), "Tidal's 320 kbps. Uses your daily allowance."),
                        .init(.youtube, Self.name(.youtube), "YouTube's AAC. Smallest files."),
                    ], selected: choice.quality) { settings.choice.quality = $0 }
                case .flac:
                    ChoiceSheet(title: "FLAC quality", choices: [
                        .init(true, "Hi-Res (24-bit/96 kHz)", "~70 MB / 4 min"),
                        .init(false, "CD (16-bit/44.1 kHz)", "~28 MB / 4 min"),
                    ], selected: choice.hiRes) { settings.choice.hiRes = $0 }
                }
            }
            .stashTheme()
        }
    }

    static func name(_ quality: DownloadChoice.Quality) -> String {
        switch quality {
        case .lossless: "Lossless (FLAC)"
        case .aac: "AAC 320"
        case .youtube: "From YouTube"
        }
    }

    private var line: some View { Rectangle().fill(Color(palette.glassBorder)).frame(height: 1) }

    /// A row that says what is picked and opens the choices (Android's SettingsValueRow).
    private func value(_ title: String, _ now: String, _ open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Text(title).stashFont(.body).foregroundStyle(Color(palette.text))
                Spacer(minLength: 0)
                Text(now).stashFont(.body).foregroundStyle(album.ink).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(palette.textTertiary)).accessibilityHidden(true)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 14)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// A row with a switch (Android's SettingsToggleRow).
    private func toggle(_ title: String, _ note: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).stashFont(.body).foregroundStyle(Color(palette.text))
                Text(note).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
        }
        .tint(album.accent)
        .padding(.horizontal, 15)
        .padding(.vertical, 14)
    }
}

/// The sheet behind a row with a value: the choices as radio rows, each with what it costs. Picking one closes it (Android's
/// SettingsChoiceSheet).
struct ChoiceSheet<Value: Hashable>: View {
    struct Choice {
        let value: Value
        let title, note: String
        init(_ value: Value, _ title: String, _ note: String) { self.value = value; self.title = title; self.note = note }
    }

    let title: String
    let choices: [Choice]
    let selected: Value
    let pick: (Value) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).stashFont(.titleSmall).padding(.horizontal, 20).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
                ForEach(choices, id: \.value) { choice in
                    let lit = choice.value == selected
                    Button {
                        pick(choice.value)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Circle().strokeBorder(lit ? album.accent : Color(palette.textTertiary), lineWidth: 2).frame(width: 19, height: 19)
                                .overlay { if lit { Circle().fill(album.accent).frame(width: 9, height: 9) } }
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(choice.title).stashFont(.body).foregroundStyle(Color(palette.text))
                                Text(choice.note).stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary))
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(lit ? .isSelected : [])
                }
            }
            .padding(.top, 28)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(CGFloat(92 + 64 * choices.count))])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
    }
}
