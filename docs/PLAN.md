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
4. **Sync (in progress).** Playlists, mixes and liked songs; the Sync tab. *Left: stacking mixes, undo.*
5. **Download (built).** Matching, Stash's Tidal (FLAC or AAC), YouTube's AAC, tagging, the queue and its page.
6. **Search and Home (built).** Search: YouTube Music's songs, artists and albums, each to download. Home: the playlists kept on the phone, Liked Songs, and the services' mixes on Android's rails. *Left: listening to a result before it is downloaded; Home's discovery sections (Daily Discover, Stash mixes, new releases), which need streaming and the recommendations engine.*
7. **About & Help (built).** The version and the licences; a log of what Stash did, a report the listener reads before sharing it, and crash reports from iOS. The log
   never holds names, passwords or the addresses of Stash's own servers.

## Getting a beta out

1. Merge into `main`. Its build leaves `Stash-unsigned.ipa`, numbered by the run, and the symbols that read its crash reports.
   Take it from that build only, never "the newest file of that name": builds of other people's pull requests land in the same list.
   `gh run list -w CI -b main -e push -s success -L 1` names the run.
   Raise `MARKETING_VERSION` in `project.yml` for every beta: SideStore only offers a version with a higher number.
2. Put the .ipa in a release on GitHub, and list it for AltStore and SideStore in `source.json` on `main`, which is the address people add:
   `python3 scripts/altstore_source.py Stash-unsigned.ipa <its address> <what is new, a text file> source.json`. The version, the build
   number and every permission are read from the app, because AltStore refuses one that says anything else than its source.
3. People add the source's address in AltStore or SideStore and install Stash from it. The tool signs it with their own Apple ID, again every
   week, and offers the next version by itself.

## Known differences from Android

- **No yt-dlp.** Android runs it through Python; iOS doesn't allow running another program. YouTube audio needs a Swift path.
- **Background work is rationed.** iOS decides when a sync may run; downloads must use background URL sessions.
- **FLAC plays natively; Opus and WebM don't** without a bundled decoder.
- **Only what you keep.** There is no streaming yet, so a playlist shows in Library once it is saved, and the rest stay on the
  account's page in the Sync tab (Android's Download mode). Android's "in your library" check comes with streaming.
- **Installing.** An unsigned build must be signed by a sideloading tool, or with an Apple Developer account. The App Store
  would probably refuse the YouTube and Tidal parts.
