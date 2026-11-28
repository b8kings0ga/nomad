#!/usr/bin/env bash
# Copyright IBM Corp. 2015, 2026
# SPDX-License-Identifier: BUSL-1.1

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
OUT_DIR="${OUT_DIR:-${PWD}/pkg/nomad_standard/release}"
version="$(tr -d '[:space:]' < nomad-min/UPSTREAM_VERSION)"
revision="$(git rev-parse HEAD)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

[[ -z "$(git status --porcelain)" ]] || { echo 'standard packages require a clean checkout' >&2; exit 1; }
pnpm install --frozen-lockfile
pnpm -F nomad-ui build
test -s ui/dist/index.html

# Use fresh UI assets without overwriting the tracked generated file or
# labeling a clean source build as containing uncommitted changes.
go-bindata-assetfs -pkg agent -prefix ui -modtime 1480000000 -tags ui \
  -o "${work}/bindata_assetfs.go" ./ui/dist/...
jq -n --arg from "${PWD}/command/agent/bindata_assetfs.go" --arg to "${work}/bindata_assetfs.go" \
  '{Replace: {($from): $to}}' > "${work}/overlay.json"

mkdir -p "${OUT_DIR}"
OUT_DIR="$(cd "${OUT_DIR}" && pwd)"
checksums="nomad-standard-${version}-SHA256SUMS"
for arch in amd64 arm64; do
  package="nomad_${version}_linux_${arch}.zip"
  GOFLAGS="${GOFLAGS:-} -overlay=${work}/overlay.json" make -B "pkg/linux_${arch}/nomad" \
    CGO_ENABLED=0 GO_TAGS='ui hashicorpmetrics release' GO_OUT="${work}/nomad"
  cp LICENSE "${work}/LICENSE.txt"
  (cd "${work}" && zip -q "${package}" nomad LICENSE.txt)
  unzip -t "${work}/${package}"
  rm "${work}/nomad"
  unzip -q "${work}/${package}" nomad -d "${work}"
  info="$(go version -m "${work}/nomad")"
  grep -Eq 'GOOS=linux$' <<<"${info}"
  grep -Eq "GOARCH=${arch}$" <<<"${info}"
  grep -Eq 'CGO_ENABLED=0$' <<<"${info}"
  run=("${work}/nomad")
  case "$(uname -m):${arch}" in
    x86_64:amd64|aarch64:arm64) ;;
    *:arm64) run=(qemu-aarch64 "${run[@]}") ;;
    *:amd64) run=(qemu-x86_64 "${run[@]}") ;;
  esac
  output="$("${run[@]}" version)"
  grep -Fxq "Nomad v${version}" <<<"${output}"
  grep -Fxq "Revision ${revision}" <<<"${output}"
  if grep -Fq 'BuildProfile nomad_min' <<<"${output}"; then
    echo 'standard package contains a minimal binary' >&2
    exit 1
  fi
  help="$("${run[@]}" job status -help)"
  grep -Fq 'nomad job status' <<<"${help}"
  printf '%s\n%s\n' "${package}" "${output}"
  (cd "${work}" && sha256sum "${package}") >> "${work}/${checksums}"
done

mv "${work}/"*.zip "${work}/${checksums}" "${OUT_DIR}/"
(cd "${OUT_DIR}" && sha256sum -c "${checksums}")
echo '==> standard Nomad packages verified'
