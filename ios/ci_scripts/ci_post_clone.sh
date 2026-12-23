#!/bin/sh
# Xcode Cloud runs this right after it copies the repo, before it builds (the name and folder are Apple's rule).
# The Xcode project in git is there so Xcode Cloud can find the app; this makes a fresh one from
# project.yml, so a Swift file added without updating the committed project is still built.
set -e

# Scripts start in ci_scripts; the project is one folder up.
cd "$(dirname "$0")/.."

RESOLVED=Orka.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
PINS=$(mktemp)
cp "$RESOLVED" "$PINS"

if ! command -v xcodegen >/dev/null; then
  HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install xcodegen
fi

# Xcode Cloud's own build number (TestFlight shows the same one).
if [ -n "$CI_BUILD_NUMBER" ]; then
  sed -i '' "s/CURRENT_PROJECT_VERSION: \"1\"/CURRENT_PROJECT_VERSION: \"$CI_BUILD_NUMBER\"/" project.yml
fi

xcodegen generate

# Xcode Cloud never picks package versions itself: it needs this file, exactly here.
mkdir -p "$(dirname "$RESOLVED")"
cp "$PINS" "$RESOLVED"

# TMDB key for "top this week": a secret environment variable in the Xcode Cloud workflow.
# Without it the app uses its fallback list.
if [ -n "$TMDB_API_KEY" ]; then
  for PLIST in Orka/Info.plist Mac/Info.plist; do
    /usr/libexec/PlistBuddy -c "Set :TMDBKey $TMDB_API_KEY" "$PLIST"
  done
else
  echo "warning: TMDB_API_KEY is not set in the Xcode Cloud workflow"
fi
