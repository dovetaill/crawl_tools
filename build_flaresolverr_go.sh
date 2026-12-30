#!/usr/bin/env bash
# Build our FlareSolverr-Go release: pinned upstream tag + patches/flaresolverr-go/<release>.patch.
# The version comes from install_flaresolverr_go.sh. The build is reproducible and fails unless the
# result has exactly the checksums that the installer and the manager pin.
# Usage: bash build_flaresolverr_go.sh [OUTPUT_DIR]     (needs git, Go and network access)
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
RELEASE="$(sed -n 's/^FS_RELEASE="\(.*\)"$/\1/p' "$ROOT/install_flaresolverr_go.sh")" # e.g. v0.11.1-p3
TAG="${RELEASE%-p*}"
COMMIT="7dad440870972ec65831059c06590a9b96371438"
export GOTOOLCHAIN="go1.26.8" # the toolchain of the upstream release binary
OUT="$(realpath -m "${1:-$ROOT/dist}")"
mkdir -p "$OUT"
SRC="$(mktemp -d)"
trap 'rm -rf "$SRC"' EXIT

git clone -q --depth 1 --branch "$TAG" -c advice.detachedHead=false https://github.com/Rorqualx/flaresolverr-go "$SRC"
[[ "$(git -C "$SRC" rev-parse HEAD)" == "$COMMIT" ]] || { echo "Upstream tag $TAG is not $COMMIT; refusing to build." >&2; exit 1; }
git -C "$SRC" apply --index "$ROOT/patches/flaresolverr-go/$RELEASE.patch"
(cd "$SRC" && go vet ./internal/... && go test -short ./internal/types ./internal/session ./internal/solver)
for arch in amd64 arm64; do
  (cd "$SRC" && CGO_ENABLED=0 GOOS=linux GOARCH="$arch" go build -trimpath -buildvcs=false \
    -ldflags "-s -w -X github.com/Rorqualx/flaresolverr-go/pkg/version.Version=${RELEASE#v}" \
    -o "$OUT/flaresolverr-go_${RELEASE#v}_linux_$arch" ./cmd/flaresolverr)
done
(cd "$OUT" && sha256sum "flaresolverr-go_${RELEASE#v}"_linux_* | tee SHA256SUMS)
while read -r sha file; do
  for script in install_flaresolverr_go.sh manage_flaresolverr_go.sh; do
    grep -Fqx "SHA_$(tr '[:lower:]' '[:upper:]' <<<"${file##*_}")=\"$sha\"" "$ROOT/$script" ||
      { echo "$script does not pin $sha for $file." >&2; exit 1; }
  done
done < "$OUT/SHA256SUMS"
echo "Built $RELEASE; checksums match the installer and the manager."
