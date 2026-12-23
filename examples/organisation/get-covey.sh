#!/bin/sh
# Fetches the covey binary of COVEY_VERSION into this directory and checks it
# against the checksums of the release. For the pipelines beside it.
set -eu
: "${COVEY_VERSION:?set it to the version of your instance, e.g. v0.20.0}"
archive="covey_${COVEY_VERSION}_linux_amd64.tar.gz"
from="${COVEY_RELEASES:-https://github.com/benjaminLedel/covey/releases/download}/${COVEY_VERSION}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/$archive" "$from/$archive"
curl -fsSL -o "$tmp/SHA256SUMS" "$from/SHA256SUMS"
(cd "$tmp" && grep " $archive\$" SHA256SUMS | sha256sum -c -)
tar -xzf "$tmp/$archive" -C . covey
