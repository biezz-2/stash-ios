#!/bin/bash
# Gives beta 1 music in an iPhone simulator, puts this build over it and says what is still there: over_beta1.sh <beta 1's Stash.app> <this Stash.app>
set -euo pipefail
OLD=$1; NEW=$2; ID=app.stashfm.ios
HERE=$(cd "$(dirname "$0")" && pwd)
PHONE=$(xcrun simctl list devices available | grep -E '^ +iPhone' | head -1 | grep -oE '[0-9A-F-]{36}')
xcrun simctl bootstatus "$PHONE" -b > /dev/null
xcrun simctl uninstall "$PHONE" $ID

run() { # <seconds> <launch arguments...>
  local wait=$1; shift
  xcrun simctl launch --terminate-running-process "$PHONE" $ID "$@" > /dev/null
  sleep "$wait"
  local running; running=$(xcrun simctl spawn "$PHONE" launchctl list)
  if [[ "$running" != *"$ID"* ]]; then echo "::error::Stash is not running after: $*"; exit 1; fi
}

kept() { # <file>: every song with its heart, plays and file, and every playlist with its songs
  xcrun simctl terminate "$PHONE" $ID; sleep 1
  local stash; stash="$(xcrun simctl get_app_container "$PHONE" $ID data)/Library/Application Support/Stash"
  {
    sqlite3 "$stash/library.db" "select 'song', id, title, artist, album, duration_ms, file_name, format, added_at, liked_at, play_count from tracks order by id"
    sqlite3 "$stash/library.db" "select 'playlist', id, service, ref, name, kind, is_on from playlists order by id"
    sqlite3 "$stash/library.db" "select 'in playlist', p.playlist_id, p.position, s.title, s.artists, s.added_at from playlist_songs p join songs s on s.id = p.song_id order by 2, 3"
    (cd "$stash" && find . -type f \( -name '*.mp3' -o -name '*.flac' -o -name '*.m4a' \) -exec shasum {} + | sort -k 2)
  } > "$1"
}

xcrun simctl install "$PHONE" "$OLD"
run 4 -tab library
DATA=$(xcrun simctl get_app_container "$PHONE" $ID data)
mkdir -p "$DATA/Documents/Demo" && cp "$HERE"/demo/* "$DATA/Documents/Demo/"
run 15 -tab library -demo YES
run 12 -tab sync -accounts YES -connected YES -pretend YES
kept before.txt
xcrun simctl install "$PHONE" "$NEW"
run 10 -tab library
kept after.txt
# And its songs still play.
run 8 -tab library -demo YES -sheet player
echo "Beta 1 left: $(grep -c '^song' before.txt) songs, $(grep -c '^playlist' before.txt) playlists, $(grep -c '^in playlist' before.txt) entries in them, $(grep -cE '\.(mp3|flac|m4a)$' before.txt) files"
if diff before.txt after.txt; then echo "All of it is there after the update"; else echo "::error::The update changed what beta 1 left"; exit 1; fi
