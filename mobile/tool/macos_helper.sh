#!/bin/sh
# Puts covey-runner into the Mac app (#885), as Contents/Helpers/covey-runner:
# the helper that keeps shared folders in step and carries agents on this
# computer. Beside it coveyd, which an agent runs in where there is no Docker
# (#922). Run by a build phase of the Xcode project, for every build.
#
# Without Go the app is built without it and shares no folders; a release
# refuses that (tool/macos_release.sh).
set -eu

go="$(PATH="$PATH:/usr/local/go/bin:/opt/homebrew/bin:/usr/local/bin" command -v go || true)"
if [ -z "$go" ]; then
  echo "warning: no Go on this machine, the app is built without covey-runner"
  exit 0
fi

repo="$SRCROOT/../.."
work="$TARGET_TEMP_DIR/covey-runner"
out="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
mkdir -p "$work" "$out"
# The web interface is embedded by a package this program shares with the
# server; it only has to be there.
if [ ! -d "$repo/web/dist" ]; then
  mkdir -p "$repo/web/dist"
  : > "$repo/web/dist/.placeholder"
fi
version="$(git -C "$repo" describe --tags --always --dirty 2>/dev/null || echo dev)"

# Xcode's own settings are for the app, not for this one.
unset SDKROOT CC CXX LD CFLAGS LDFLAGS MACOSX_DEPLOYMENT_TARGET 2>/dev/null || true
for program in covey-runner coveyd; do
  parts=""
  for arch in ${ARCHS:-arm64}; do
    case "$arch" in x86_64) goarch=amd64 ;; *) goarch="$arch" ;; esac
    (cd "$repo" && CGO_ENABLED=0 GOOS=darwin GOARCH="$goarch" "$go" build -trimpath \
      -ldflags "-s -w -X covey/internal/buildinfo.version=$version" -o "$work/$program-$goarch" "./cmd/$program")
    parts="$parts $work/$program-$goarch"
  done
  # shellcheck disable=SC2086
  lipo -create $parts -output "$out/$program"
  codesign --force --options runtime --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$out/$program"
done
