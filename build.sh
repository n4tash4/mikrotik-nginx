#!/usr/bin/env sh

VERSION=0.1.0

set -eu

build_arch() {
    _name="$1"
    _platform="$2"
    _runtime_base="$3"
    _out="nginx-${_name}.tar"

    echo ">>> Building ${_name}  (${_platform}, base ${_runtime_base}) -> ${_out}"
    rm -f "${_out}"

    docker buildx build \
      --no-cache \
      --build-arg RUNTIME_BASE="${_runtime_base}" \
      --platform "${_platform}" \
      --load -t "nginx-mikrotik:${VERSION}-${_name}" .

    skopeo copy \
      "docker-daemon:nginx-mikrotik:${VERSION}-${_name}" \
      "docker-archive:${_out}"

    echo ">>> Done: ${_out}"
}

build_arch arm64 "linux/arm64" "arm64v8/debian:bookworm-slim"

echo ">>> Build complete."
ls -lh nginx-*.tar 2>/dev/null || true
