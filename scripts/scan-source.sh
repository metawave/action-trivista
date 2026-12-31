#!/usr/bin/env bash
# Scans the checkout with Trivy: a CycloneDX SBOM and a scan with misconfigurations and secrets.
# Env: OUTPUT_DIR, TRIVY_HOME (its .m2/repository is the local Maven repository Trivy reads).
set -euo pipefail

ignore=()
[ -f .trivyignore.yaml ] && ignore=(--ignorefile .trivyignore.yaml)

export HOME=${TRIVY_HOME:-$HOME}
export TRIVY_DISABLE_TELEMETRY=true TRIVY_SKIP_VERSION_CHECK=true

# --offline-scan: dependencies come from lockfiles and the local Maven repository, never from Maven Central.
trivy fs --offline-scan --skip-db-update --quiet --format cyclonedx --output "$OUTPUT_DIR/sbom.cdx.json" "${ignore[@]}" .
trivy fs --offline-scan --skip-db-update --quiet --format json --scanners misconfig,secret --show-suppressed \
  --list-all-pkgs=false --output "$OUTPUT_DIR/scan.json" "${ignore[@]}" .

bash "$(dirname "${BASH_SOURCE[0]}")/summary.sh" "$OUTPUT_DIR/sbom.cdx.json" "$OUTPUT_DIR/scan.json"
