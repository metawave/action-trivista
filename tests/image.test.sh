#!/usr/bin/env bash
# Tests scripts/scan-image.sh input checks and scripts/upload.sh image uploads against tests/mock-trivista.py.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
digest=sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
failures=0

fail() { echo "FAIL: $test_name: $*"; failures=$((failures + 1)); }
expect_equal() { [ "$2" = "$3" ] || fail "$1: expected '$3', got '$2'"; }

test_name="missing or invalid digest fails before scanning"
for bad in "" sha256:abc bbbbbbbb sha512:$(printf 'b%.0s' {1..64}); do
  work=$(mktemp -d)
  IMAGE=ghcr.io/acme/shop DIGEST=$bad OUTPUT_DIR=$work GITHUB_OUTPUT=$work/output \
    bash "$here/../scripts/scan-image.sh" > "$work/log" 2>&1
  code=$?
  expect_equal "digest '$bad'" "$code" 1
  grep -q "digest input" "$work/log" || fail "digest '$bad': unexpected error: $(cat "$work/log")"
  rm -rf "$work"
done
echo "ok: $test_name"

test_name="image name without tag or digest"
for ref in ghcr.io/acme/shop:v1 ghcr.io/acme/shop@sha256:cc localhost:5000/shop:v1 localhost:5000/shop; do
  name=${ref%@*}
  case ${name##*/} in *:*) name=${name%:*} ;; esac
  case $ref in localhost*) expect_equal "$ref" "$name" localhost:5000/shop ;; *) expect_equal "$ref" "$name" ghcr.io/acme/shop ;; esac
done
echo "ok: $test_name"

# run_upload [VAR=value ...]: runs upload.sh as an image upload in a fresh checkout against a mock answering 201.
run_upload() {
  work=$(mktemp -d)
  mkdir -p "$work/checkout" "$work/temp" "$work/out"
  echo '{"bomFormat":"CycloneDX"}' > "$work/out/sbom.cdx.json"
  echo '{"SchemaVersion":2}' > "$work/out/scan.json"
  : > "$work/requests.jsonl"
  python3 "$here/mock-trivista.py" 18190 "$work/requests.jsonl" 201 &
  mock=$!
  for _ in $(seq 50); do curl --silent --output /dev/null "http://127.0.0.1:18190/" && break; sleep 0.1; done
  (cd "$work/checkout" && env -i PATH="$PATH" \
    RUNNER_TEMP="$work/temp" GITHUB_WORKSPACE="$work/checkout" \
    GITHUB_REPOSITORY=acme/shop GITHUB_REF=refs/heads/main GITHUB_REF_NAME=main GITHUB_SHA=$sha \
    DEFAULT_BRANCH=main SBOM="$work/out/sbom.cdx.json" SCAN="$work/out/scan.json" \
    IMAGE=ghcr.io/acme/shop DIGEST=$digest \
    TRIVISTA_TOKEN=trv_secret TRIVISTA_URL="http://127.0.0.1:18190" TRIVISTA_RETRY_DELAY=0 \
    "$@" bash "$here/../scripts/upload.sh") > "$work/log" 2>&1
  code=$?
  kill $mock
  wait $mock 2> /dev/null
  requests=$(wc -l < "$work/requests.jsonl")
}
field() { sed -n '1p' "$work/requests.jsonl" | jq -r "$1"; }
finish() { rm -rf "$work"; echo "ok: $test_name"; }

test_name="image version of a branch build"
run_upload
expect_equal exit "$code" 0
expect_equal path "$(field .path)" /api/image_versions
expect_equal fields "$(field '.fields | del(.sbom, .scan, .ignore) | to_entries | sort_by(.key) | map("\(.key)=\(.value)") | join(",")')" \
  "branch=main,commit=$sha,digest=$digest,image=ghcr.io/acme/shop,product=shop,repo=shop"
finish

test_name="image version of a tag build names the tag"
run_upload GITHUB_REF=refs/tags/v1.4.0 GITHUB_REF_NAME=v1.4.0
expect_equal exit "$code" 0
expect_equal tag "$(field .fields.tag)" v1.4.0
expect_equal branch "$(field '.fields | has("branch")')" false
finish

test_name="image upload with an invalid digest fails before any request"
run_upload DIGEST=sha256:short
expect_equal exit "$code" 1
expect_equal requests "$requests" 0
finish

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "all image tests passed"
