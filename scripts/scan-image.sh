#!/usr/bin/env bash
# Scans a pushed image by digest with Trivy: a CycloneDX SBOM and a scan with misconfigurations and secrets.
# Env: IMAGE, DIGEST, PLATFORM (optional), OUTPUT_DIR. Writes image=<name without tag or digest> to GITHUB_OUTPUT.
set -euo pipefail

[[ ${DIGEST:-} =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "::error::the digest input must be sha256: followed by 64 hex digits"; exit 1; }
[ -n "${IMAGE:-}" ] || { echo "::error::the image input is empty"; exit 1; }
# A tag sits after the last slash, a registry port before it.
name=${IMAGE%@*}
case ${name##*/} in *:*) name=${name%:*} ;; esac

ignore=()
[ -f .trivyignore.yaml ] && ignore=(--ignorefile .trivyignore.yaml)
platform=()
[ -n "${PLATFORM:-}" ] && platform=(--platform "$PLATFORM")

export TRIVY_DISABLE_TELEMETRY=true TRIVY_SKIP_VERSION_CHECK=true

trivy image --skip-db-update --quiet "${platform[@]}" --format cyclonedx --output "$OUTPUT_DIR/sbom.cdx.json" "${ignore[@]}" "$name@$DIGEST"
trivy image --skip-db-update --quiet "${platform[@]}" --format json --scanners misconfig,secret \
  --image-config-scanners misconfig,secret --show-suppressed --list-all-pkgs=false \
  --output "$OUTPUT_DIR/scan.json" "${ignore[@]}" "$name@$DIGEST"

echo "image=$name" >> "$GITHUB_OUTPUT"
bash "$(dirname "${BASH_SOURCE[0]}")/summary.sh" "$OUTPUT_DIR/sbom.cdx.json" "$OUTPUT_DIR/scan.json"
