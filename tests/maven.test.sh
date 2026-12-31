#!/usr/bin/env bash
# Tests scripts/maven.sh with a fake Maven.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/checkout/module-a" "$work/checkout/module-b" "$work/bin" "$work/repository"
for pom in pom.xml module-a/pom.xml module-b/pom.xml; do echo '<project/>' > "$work/checkout/$pom"; done

cat > "$work/fake" <<'EOF'
#!/usr/bin/env bash
# Bash-only syntax, as in Debian's mvn.
flags=("$@")
for flag in "${flags[@]}"; do
  case $flag in
    dependency:collect) call=collect ;;
    *:install-file) call=install ;;
    -Dfile=*) call="$call ${flag#-Dfile=}" ;;
  esac
done
echo "$call" >> "$MAVEN_LOG"
if [ "${FAIL_ON:-}" = "$call" ]; then exit 1; fi
EOF
cp "$work/fake" "$work/bin/mvn"
chmod +x "$work/bin/mvn"
printf '#!/bin/sh\nexit 0\n' > "$work/bin/java"
chmod +x "$work/bin/java"

run_maven() {
  : > "$work/calls"
  code=0
  (cd "$work/checkout" && PATH="$work/bin:$PATH" GITHUB_WORKSPACE="$work/checkout" \
    MAVEN_REPOSITORY="$work/repository" MAVEN_LOG="$work/calls" FAIL_ON="$1" \
    bash "$here/../scripts/maven.sh") > "$work/log" 2>&1 || code=$?
  calls=$(paste -sd, "$work/calls")
}

check() {
  local name=$1 expected_code=$2 expected_calls=$3
  if [ "$code" -ne "$expected_code" ] || [ "$calls" != "$expected_calls" ]; then
    echo "FAIL: $name: exit $code (expected $expected_code), calls '$calls' (expected '$expected_calls')"
    cat "$work/log"
    exit 1
  fi
  if [ "$expected_code" -ne 0 ] && ! grep -q '::error::resolving Maven dependencies' "$work/log"; then
    echo "FAIL: $name: error message missing"
    cat "$work/log"
    exit 1
  fi
  echo "ok: $name"
}

all='collect,install ./module-a/pom.xml,install ./module-b/pom.xml,install ./pom.xml'

run_maven ''
check "successful Maven run" 0 "$all"

run_maven collect
check "failed collect stops even if install-file would succeed" 1 'collect'

run_maven 'install ./module-a/pom.xml'
check "failed install-file stops" 1 'collect,install ./module-a/pom.xml'

cp "$work/fake" "$work/checkout/mvnw"
chmod +x "$work/checkout/mvnw"
run_maven ''
check "executable bash wrapper" 0 "$all"

chmod -x "$work/checkout/mvnw"
run_maven ''
check "non-executable bash wrapper" 0 "$all"

python3 - "$work/checkout/mvnw" <<'EOF'
import sys
p = sys.argv[1]
s = open(p).read()
s = s.replace('#!/usr/bin/env bash', '#!/bin/sh')
s = s.replace('flags=("$@")', '')
s = s.replace('"${flags[@]}"', '"$@"')
open(p, 'w').write(s)
EOF
run_maven ''
check "non-executable sh wrapper" 0 "$all"

echo "all Maven tests passed"
