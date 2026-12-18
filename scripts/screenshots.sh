#!/bin/bash
# Installs the app in an iPhone simulator and photographs each tab in dark and light: screenshots.sh <Stash.app> <folder>
set -euo pipefail
APP=$1; OUT=$2; ID=app.stashfm.ios
mkdir -p "$OUT"
PHONE=$(xcrun simctl list devices available | grep -E '^ +iPhone' | head -1 | grep -oE '[0-9A-F-]{36}')
xcrun simctl list devices available | grep "$PHONE"
xcrun simctl bootstatus "$PHONE" -b > /dev/null
xcrun simctl install "$PHONE" "$APP"
for look in dark light; do
  xcrun simctl ui "$PHONE" appearance $look
  for tab in home library search sync settings; do
    xcrun simctl launch --terminate-running-process "$PHONE" $ID -tab $tab > /dev/null
    sleep 4
    # Still running after four seconds, or it crashed.
    # (Read whole first: grep -q closing the pipe early fails the pipeline under pipefail.)
    xcrun simctl io "$PHONE" screenshot "$OUT/$look-$tab.png" 2> /dev/null
    running=$(xcrun simctl spawn "$PHONE" launchctl list)
    if [[ "$running" != *"$ID"* ]]; then
      echo "::error::Stash is not running on $tab ($look)"
      cp ~/Library/Logs/DiagnosticReports/Stash* "$OUT/" 2> /dev/null || true
      exit 1
    fi
  done
done
ls -l "$OUT"
