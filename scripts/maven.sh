#!/usr/bin/env bash
# Fills a local Maven repository with the POMs Trivy needs to resolve parents, BOMs and transitive dependencies.
# Runs in every Maven project root of the checkout: a directory with a pom.xml whose parents have none.
# Env: MAVEN_REPOSITORY, the local repository to fill.
set -euo pipefail

pom_files=$(find . -name pom.xml -not -path '*/target/*' -not -path '*/node_modules/*' -not -path './.git/*' | sort)
roots=()
while IFS= read -r pom; do
  [ -n "$pom" ] || continue
  dir=$(dirname "$pom")
  root=true
  parent=$dir
  while [ "$parent" != "." ]; do
    parent=$(dirname "$parent")
    if [ -f "$parent/pom.xml" ]; then root=false; break; fi
  done
  if $root; then roots+=("$dir"); fi
done <<< "$pom_files"

if [ ${#roots[@]} -eq 0 ]; then
  echo "No pom.xml found, skipping Maven"
  exit 0
fi

command -v java > /dev/null || { echo "::error::pom.xml found, but java is not available"; exit 1; }

for root in "${roots[@]}"; do
  # The wrapper next to the project or in a parent directory, otherwise the Maven on PATH.
  maven=""
  dir=$(cd "$root" && pwd)
  while :; do
    if [ -f "$dir/mvnw" ]; then maven="$dir/mvnw"; break; fi
    [ "$dir" = "$GITHUB_WORKSPACE" ] || [ "$dir" = / ] && break
    dir=$(dirname "$dir")
  done
  if [ -z "$maven" ]; then
    maven=$(command -v mvn) || { echo "::error::pom.xml found in $root, but neither mvnw nor mvn is available"; exit 1; }
  fi

  maven_command=("$maven")
  if [ ! -x "$maven" ]; then
    IFS= read -r shebang < "$maven" || true
    case $shebang in
      *bash*) maven_command=(bash "$maven") ;;
      *) maven_command=(sh "$maven") ;;
    esac
  fi

  echo "Resolving Maven dependencies in $root"
  (
    trap 'if [ $? -ne 0 ]; then echo "::error::resolving Maven dependencies in $root failed; not uploading an incomplete SBOM"; fi' EXIT
    cd "$root"
    # dependency:collect downloads the POMs of dependencies, parents and BOMs without building or downloading jars.
    "${maven_command[@]}" --batch-mode --no-transfer-progress dependency:collect -Dmaven.repo.local="$MAVEN_REPOSITORY"
    # Multi-module builds refer to their own modules, which Maven never downloads; install those POMs locally.
    modules=$(find . -name pom.xml -not -path '*/target/*' | sort)
    while IFS= read -r pom; do
      [ -n "$pom" ] || continue
      "${maven_command[@]}" --batch-mode --no-transfer-progress --quiet \
        org.apache.maven.plugins:maven-install-plugin:3.1.3:install-file \
        -Dfile="$pom" -DpomFile="$pom" -Dpackaging=pom -Dmaven.repo.local="$MAVEN_REPOSITORY"
    done <<< "$modules"
  )
done
pom_count=$(find "$MAVEN_REPOSITORY" -name '*.pom' | wc -l)
echo "$pom_count POMs in the local Maven repository"
