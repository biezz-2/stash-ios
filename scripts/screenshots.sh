#!/bin/bash
# Installs the app in an iPhone simulator and photographs its screens: screenshots.sh <Stash.app> <folder>
set -euo pipefail
APP=$1; OUT=$2; ID=app.stashfm.ios
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$OUT"
PHONE=$(xcrun simctl list devices available | grep -E '^ +iPhone' | head -1 | grep -oE '[0-9A-F-]{36}')
xcrun simctl list devices available | grep "$PHONE"
xcrun simctl bootstatus "$PHONE" -b > /dev/null
xcrun simctl uninstall "$PHONE" $ID
xcrun simctl install "$PHONE" "$APP"

shot() { # <name> <seconds to wait> <launch arguments...>
  local name=$1 wait=$2; shift 2
  xcrun simctl launch --terminate-running-process "$PHONE" $ID "$@" > /dev/null
  sleep "$wait"
  xcrun simctl io "$PHONE" screenshot "$OUT/$name.png" 2> /dev/null
  # Still running, or it crashed. (Read whole first: grep -q closing the pipe early fails the pipeline under pipefail.)
  local running; running=$(xcrun simctl spawn "$PHONE" launchctl list)
  if [[ "$running" != *"$ID"* ]]; then
    echo "::error::Stash is not running on $name"
    cp ~/Library/Logs/DiagnosticReports/Stash* "$OUT/" 2> /dev/null || true
    exit 1
  fi
}

xcrun simctl ui "$PHONE" appearance dark
shot dark-first 4 -tab home
shot dark-second 4 -tab home
shot dark-accounts-nameless 5 -tab settings -page accounts -accounts YES -nameless YES
shot dark-signin-spotify 15 -tab settings -page accounts -signin spotify
shot dark-signin-youtube 15 -tab settings -page accounts -signin youtubeMusic
ls -l "$OUT"
