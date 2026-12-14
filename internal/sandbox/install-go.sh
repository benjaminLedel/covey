#!/bin/sh
# Installs the Go toolchain into /usr/local/go, from the official archive on
# go.dev, checked against its published SHA-256. Shared by every image that
# carries Go (Dockerfile.sandbox.dev, Dockerfile.sandbox.dev-go — and with dev,
# dev-full), for the same reason install-php.sh is shared: one version, one
# place, no drift between images.
#
#   install-go.sh
#
# The toolchain sits in the image and not in the home: the home is walked at
# every wake and written back after every run, and an agent that fetched Go
# into it would pay ~250 MB there for good. The module and build caches DO live
# in the home (GOPATH/GOCACHE, set in the Dockerfiles), because a second `go
# build` in the same project should cost nothing — the same trade the npm cache
# makes in dev-web.
#
# A newer Go than the one here is not a reason to fetch one: go.mod's
# `toolchain` line makes `go` download the version a project pins by itself
# (GOTOOLCHAIN=auto, the default), into the module cache.
set -eu

GO_VERSION=1.27.5
GO_SHA256_AMD64=174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91
GO_SHA256_ARM64=6646f0fca41f88090aef3ebbfc2b93a80b33c329f16f8a140302809eea0ebbdb

case "$(dpkg --print-architecture)" in
    amd64) arch=amd64; sum="$GO_SHA256_AMD64" ;;
    arm64) arch=arm64; sum="$GO_SHA256_ARM64" ;;
    *) echo "nicht unterstützte Architektur: $(dpkg --print-architecture)" >&2; exit 1 ;;
esac

tmp="$(mktemp -d)"
curl -fsSL -o "$tmp/go.tar.gz" "https://go.dev/dl/go${GO_VERSION}.linux-${arch}.tar.gz"
echo "${sum}  $tmp/go.tar.gz" | sha256sum -c -
rm -rf /usr/local/go
tar -xzf "$tmp/go.tar.gz" -C /usr/local
rm -rf "$tmp"
ln -sf /usr/local/go/bin/go /usr/local/bin/go
ln -sf /usr/local/go/bin/gofmt /usr/local/bin/gofmt
go version
