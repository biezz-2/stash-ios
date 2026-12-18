# Stash for iPhone

The Android app, rebuilt in Swift: the same screens, names and look. Each screen is written from its Kotlin source in
`rawnaldclark/Stash`; where the two differ, Android is right unless iOS can't do it.

- `StashKit/` is everything that isn't a screen (models, services, matching, library). Plain Swift, tested on Linux.
- `App/` is SwiftUI and what only exists on iOS (playback, background work, Keychain).

## The first version: connect, sync, download, play offline

1. **Frame (done).** Theme, fonts, icons, the five tabs, CI with screenshots. *Done when CI is green.*
2. **Library and playback (done).** The database, importing audio files, Library, the mini player, Now Playing, the queue, shuffle,
   the lock screen, background audio. Useful alone, and it proves the audio engine before anything depends on it.
3. **Connect (built).** Spotify and YouTube Music sign-in, logins in the Keychain. *Still to prove: a real sign-in, which needs a real account.*
4. **Sync.** Playlists, mixes and liked songs; the Sync tab.
5. **Download.** Matching, the lossless sources and YouTube, tagging, offline play.
6. **Search and Home.**

## Known differences from Android

- **No yt-dlp.** Android runs it through Python; iOS doesn't allow running another program. YouTube audio needs a Swift path.
- **Background work is rationed.** iOS decides when a sync may run; downloads must use background URL sessions.
- **FLAC plays natively; Opus and WebM don't** without a bundled decoder.
- **Installing.** An unsigned build must be signed by a sideloading tool, or with an Apple Developer account. The App Store
  would probably refuse the YouTube and Tidal parts.
