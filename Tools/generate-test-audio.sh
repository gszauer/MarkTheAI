#!/bin/sh
# Generate local speech samples for the XCTest target on macOS.
set -eu
cd "$(dirname "$0")/../Tests/Fixtures"
for file in request continuation; do
  if [ -e "$file.wav" ]; then
    echo "Keeping existing $file.wav"
    continue
  fi
  case "$file" in
    request) text="Add coffee to my grocery list for tomorrow." ;;
    continuation) text="And add an apple, too." ;;
  esac
  say -v Samantha --file-format=WAVE --data-format=LEI16@16000 -o "$file.wav" "$text"
done
