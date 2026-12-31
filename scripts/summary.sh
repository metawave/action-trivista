#!/usr/bin/env bash
# Logs how many components the SBOM has and how many misconfigurations and secrets the scan found, per severity.
# Never logs finding details or paths, because logs of public repositories are public.
set -euo pipefail

sbom=$1
scan=$2
components=$(jq '.components // [] | length' "$sbom")
echo "SBOM components: $components"
jq -r '
  [.Results[]? | (.Misconfigurations // [])[], (.Secrets // [])[],
    ((.ExperimentalModifiedFindings // [])[] | select(.Status == "ignored") | .Finding)]
  | group_by(.Severity) | map("\(.[0].Severity): \(length)") | join(", ")
  | if . == "" then "none" else . end
  | "Misconfigurations and secrets: \(.)"' "$scan"
