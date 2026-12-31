#!/usr/bin/env bash
# Uploads a CycloneDX SBOM and a Trivy scan (misconfigurations and secrets) to Trivista, with the checkout's
# .trivyignore.yaml. Without IMAGE it uploads the commit to /api/commits, with IMAGE and DIGEST the image version to
# /api/image_versions.
# Env: TRIVISTA_URL, TRIVISTA_TOKEN, SBOM, SCAN, PRODUCT (default: the repository name), IMAGE, DIGEST,
# DEFAULT_BRANCH (github.event.repository.default_branch), RUNNER_TEMP and the GITHUB_* variables of the run.
set -euo pipefail

fail() {
  echo "::error::$*"
  exit 1
}

[ -n "${TRIVISTA_TOKEN:-}" ] || fail "the token input is empty"
echo "::add-mask::$TRIVISTA_TOKEN"

url=${TRIVISTA_URL%/}
# Plain HTTP is accepted only for a mock server on this machine, so tests need no TLS.
if [[ ! $url =~ ^https://[^/]+ ]] && [[ ! $url =~ ^http://(127\.0\.0\.1|localhost|\[::1\])(:[0-9]+)?$ ]]; then
  fail "the url input must be an https:// URL"
fi

for file in "${SBOM:-}" "${SCAN:-}"; do
  [ -n "$file" ] && [ -s "$file" ] || fail "missing scan output: ${file:-unset}"
done

repo=${GITHUB_REPOSITORY#*/}
product=${PRODUCT:-$repo}
# A pull request's source branch, otherwise the pushed branch or tag.
ref=${GITHUB_HEAD_REF:-$GITHUB_REF_NAME}

form=(--form-string "product=$product" --form-string "repo=$repo" --form-string "commit=$GITHUB_SHA")
if [ -n "${IMAGE:-}" ]; then
  endpoint=image_versions
  [[ ${DIGEST:-} =~ ^sha256:[0-9a-f]{64}$ ]] || fail "the digest input must be sha256: followed by 64 hex digits"
  form+=(--form-string "image=$IMAGE" --form-string "digest=$DIGEST")
  # An image built from a Git tag is uploaded with the tag, so that it can join the product's next state.
  if [[ $GITHUB_REF == refs/tags/* ]]; then
    form+=(--form-string "tag=$GITHUB_REF_NAME")
  else
    form+=(--form-string "branch=$ref")
  fi
else
  endpoint=commits
  # A commit lands on a branch: a tag build uploads it on the default branch.
  if [[ $GITHUB_REF == refs/tags/* ]]; then
    ref=${DEFAULT_BRANCH:?default branch unknown}
  fi
  form+=(--form-string "branch=$ref")
fi

form+=(-F "sbom=@$SBOM" -F "scan=@$SCAN")
ignore="$GITHUB_WORKSPACE/.trivyignore.yaml"
if [ -s "$ignore" ]; then
  form+=(-F "ignore=@$ignore")
fi

files=("$SBOM" "$SCAN")
[ -s "$ignore" ] && files+=("$ignore")
size=$(cat "${files[@]}" | wc -c)
if [ "$size" -gt $((20 * 1024 * 1024)) ]; then
  fail "SBOM, scan and ignore file are $size bytes together; Trivista accepts at most 20 MB"
fi

work=$(mktemp -d "${RUNNER_TEMP:-/tmp}/trivista-upload.XXXXXX")
trap 'rm -rf "$work"' EXIT
# The header goes through a file, so the token is not on curl's command line.
printf 'Authorization: Bearer %s\n' "$TRIVISTA_TOKEN" > "$work/header"

echo "Uploading to /api/$endpoint (product: $product, repo: $repo, commit: ${GITHUB_SHA:0:8})"
# Uploads are idempotent, so they are sent again after a connection error, 429 or 5xx: 5 attempts within about a minute.
status=000
for delay in "${TRIVISTA_RETRY_DELAY:-15}" "${TRIVISTA_RETRY_DELAY:-15}" "${TRIVISTA_RETRY_DELAY:-15}" "${TRIVISTA_RETRY_DELAY:-15}" 0; do
  status=$(curl --silent --show-error --no-progress-meter --connect-timeout 15 --max-time 300 \
    --output "$work/answer" --write-out '%{http_code}' \
    --header @"$work/header" "${form[@]}" "$url/api/$endpoint") || status=000
  case $status in
    000 | 408 | 429 | 5??) ;;
    *) break ;;
  esac
  if [ "$delay" != 0 ]; then
    echo "HTTP $status, retrying in ${delay}s"
    sleep "$delay"
  fi
done

case $status in
  200 | 201)
    link=$(jq -r '.url // empty' "$work/answer" 2>/dev/null || true)
    echo "Uploaded (HTTP $status)${link:+: $link}"
    ;;
  401)
    fail "Trivista refused the token (401): it is expired, revoked or not an upload token"
    ;;
  *)
    message=$(jq -r '.error // empty' "$work/answer" 2>/dev/null || true)
    fail "Trivista did not accept the upload (HTTP $status)${message:+: $message}"
    ;;
esac
