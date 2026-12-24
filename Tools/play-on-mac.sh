#!/bin/zsh
# Builds Movement for this Mac and opens it. The build stays out of the iCloud-synced Desktop, where signing fails.
set -e
cd ${0:a:h}/..
out=~/Library/Caches/MovementMac
echo "Building, the first time takes a minute or two..."
xcodebuild -project Movement.xcodeproj -scheme Movement -configuration Release -destination 'platform=macOS' -derivedDataPath $out build -quiet
# An older copy that is still open would just come to the front.
pkill -f "$out/Build/Products/Release/Movement.app" && sleep 1 || true
open $out/Build/Products/Release/Movement.app "$@"
