#!/usr/bin/env bash
# Tests scripts/upload.sh against tests/mock-trivista.py.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
upload="$here/../scripts/upload.sh"
sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
failures=0
port=18080
ignore_file=true

fail() { echo "FAIL: $test_name: $*"; failures=$((failures + 1)); }
expect_equal() { [ "$2" = "$3" ] || fail "$1: expected '$3', got '$2'"; }

# run_upload STATUS[,STATUS...] [VAR=value ...]: runs upload.sh in a fresh checkout against a mock answering STATUS.
run_upload() {
  local statuses=$1
  shift
  work=$(mktemp -d)
  mkdir -p "$work/checkout" "$work/temp" "$work/out"
  echo '{"bomFormat":"CycloneDX"}' > "$work/out/sbom.cdx.json"
  echo '{"SchemaVersion":2}' > "$work/out/scan.json"
  $ignore_file && echo 'vulnerabilities: []' > "$work/checkout/.trivyignore.yaml"
  : > "$work/requests.jsonl"
  port=$((port + 1))
  python3 "$here/mock-trivista.py" "$port" "$work/requests.jsonl" "$statuses" &
  mock=$!
  for _ in $(seq 50); do curl --silent --output /dev/null "http://127.0.0.1:$port/" && break; sleep 0.1; done

  (cd "$work/checkout" && env -i PATH="$PATH" \
    RUNNER_TEMP="$work/temp" GITHUB_WORKSPACE="$work/checkout" \
    GITHUB_REPOSITORY=acme/shop GITHUB_REF=refs/heads/main GITHUB_REF_NAME=main GITHUB_SHA=$sha \
    DEFAULT_BRANCH=main SBOM="$work/out/sbom.cdx.json" SCAN="$work/out/scan.json" \
    TRIVISTA_TOKEN=trv_secret TRIVISTA_URL="http://127.0.0.1:$port" TRIVISTA_RETRY_DELAY=0 \
    "$@" bash "$upload") > "$work/log" 2>&1
  code=$?
  kill $mock
  wait $mock 2> /dev/null
  log=$(cat "$work/log")
  requests=$(wc -l < "$work/requests.jsonl")
}

field() { sed -n "${3:-1}p" "$work/requests.jsonl" | jq -r "$2"; }

finish() {
  if grep -v '^::add-mask::trv_secret$' "$work/log" > "$work/unmasked" && grep -q trv_secret "$work/unmasked"; then fail "the token appears in the log"; fi
  if [ -n "$(ls -A "$work/temp")" ]; then fail "temporary files left in RUNNER_TEMP"; fi
  rm -rf "$work"
  echo "ok: $test_name"
}

test_name="commit upload"
run_upload 201
expect_equal exit "$code" 0
expect_equal requests "$requests" 1
expect_equal path "$(field x .path)" /api/commits
expect_equal authorization "$(field x .authorization)" "Bearer trv_secret"
expect_equal fields "$(field x '.fields | del(.sbom, .scan, .ignore) | to_entries | sort_by(.key) | map("\(.key)=\(.value)") | join(",")')" \
  "branch=main,commit=$sha,product=shop,repo=shop"
expect_equal ignore "$(field x .fields.ignore.content)" "vulnerabilities: []"
expect_equal sbom "$(field x .fields.sbom.filename)" sbom.cdx.json
finish

test_name="product input and branch starting with @"
run_upload 200 PRODUCT=webshop GITHUB_REF=refs/heads/@x GITHUB_REF_NAME=@x
expect_equal exit "$code" 0
expect_equal product "$(field x .fields.product)" webshop
expect_equal branch "$(field x .fields.branch)" @x
finish

test_name="tag build uploads the commit on the default branch"
run_upload 201 GITHUB_REF=refs/tags/v1.4.0 GITHUB_REF_NAME=v1.4.0 DEFAULT_BRANCH=master
expect_equal exit "$code" 0
expect_equal branch "$(field x .fields.branch)" master
finish

test_name="without .trivyignore.yaml no ignore part is sent"
ignore_file=false
run_upload 201
ignore_file=true
expect_equal exit "$code" 0
expect_equal ignore "$(field x '.fields | has("ignore")')" false
finish

test_name="refused upload fails with Trivista's message and is not retried"
run_upload 422
expect_equal exit "$code" 1
expect_equal requests "$requests" 1
[[ $log == *"mock refused with 422"* ]] || fail "message missing: $log"
finish

test_name="refused token"
run_upload 401
expect_equal exit "$code" 1
[[ $log == *"refused the token (401)"* ]] || fail "message missing: $log"
finish

test_name="429 and 503 are retried"
run_upload 429,503,201
expect_equal exit "$code" 0
expect_equal requests "$requests" 3
finish

test_name="dropped connections are retried"
run_upload 0,0,201
expect_equal exit "$code" 0
expect_equal requests "$requests" 3
finish

test_name="persistent 500 fails after retries"
run_upload 500
expect_equal exit "$code" 1
expect_equal requests "$requests" 5
finish

test_name="plain HTTP to a remote host is refused"
run_upload 201 TRIVISTA_URL=http://trivista.example
expect_equal exit "$code" 1
expect_equal requests "$requests" 0
finish

test_name="missing scan output fails before any request"
run_upload 201 SCAN=/nonexistent/scan.json
expect_equal exit "$code" 1
expect_equal requests "$requests" 0
finish

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "all upload tests passed"
