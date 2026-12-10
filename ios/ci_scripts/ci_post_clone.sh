#!/bin/sh

# Xcode Cloud post-clone script for Flutter iOS builds.
# Docs: https://docs.flutter.dev/deployment/cd#xcode-cloud

set -euo pipefail

# Navigate to the repository root (the Flutter project root).
cd "$CI_PRIMARY_REPOSITORY_PATH"

# Install Flutter SDK (stable) if not already cached.
if [ ! -d "$HOME/flutter" ]; then
  git clone https://github.com/flutter/flutter.git --depth 1 -b stable "$HOME/flutter"
fi
export PATH="$PATH:$HOME/flutter/bin"

# Pre-download iOS artifacts and fetch Dart/Flutter dependencies.
flutter precache --ios
flutter pub get

# Generate Release iOS build config (Generated.xcconfig, SwiftPM packages, etc.).
flutter build ios --config-only --release --no-codesign

# Ensure CocoaPods is available and install Pods (e.g. flutter_opus).
if ! command -v pod >/dev/null 2>&1; then
  HOMEBREW_NO_AUTO_UPDATE=1 brew install cocoapods
fi

cd ios
pod install

exit 0
