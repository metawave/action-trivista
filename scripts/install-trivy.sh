#!/usr/bin/env bash
# Installs the pinned Trivy release into RUNNER_TEMP after checking its checksum, and puts it on PATH.
set -euo pipefail

case $(uname -m) in
  x86_64) arch=64bit checksum=$TRIVY_SHA256_LINUX_64BIT ;;
  aarch64 | arm64) arch=ARM64 checksum=$TRIVY_SHA256_LINUX_ARM64 ;;
  *) echo "::error::unsupported architecture: $(uname -m)"; exit 1 ;;
esac

archive="trivy_${TRIVY_VERSION}_Linux-${arch}.tar.gz"
dir="$RUNNER_TEMP/trivy"
mkdir -p "$dir"
curl --silent --show-error --fail --location --retry 3 --connect-timeout 15 \
  --output "$dir/$archive" "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/$archive"
echo "$checksum  $dir/$archive" | sha256sum --check --quiet
tar -xzf "$dir/$archive" -C "$dir" trivy
echo "$dir" >> "$GITHUB_PATH"
echo "Trivy $TRIVY_VERSION installed"
