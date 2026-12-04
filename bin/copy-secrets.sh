#!/usr/bin/env bash
# Copies the secrets the cftlib chart needs into a team's own AAT vault. Prints names only, never values.
# Usage: bin/copy-secrets.sh <team-vault> [subscription]   e.g. bin/copy-secrets.sh pcs-aat DCD-CFTAPPS-STG
set -uo pipefail
TARGET=${1:?usage: bin/copy-secrets.sh <team-vault> [subscription]}
SUB=${2:-DCD-CFTAPPS-STG}
umask 077
DIR=$(mktemp -d)
trap 'rm -rf "$DIR"' EXIT

copy() {
  local src=$1 name=$2 version=${3:-}
  local file=$DIR/value
  rm -f "$file"
  if ! az keyvault secret download --vault-name "$src" --name "$name" ${version:+--version "$version"} \
      --subscription "$SUB" --file "$file" >/dev/null 2>"$DIR/err"; then
    echo "FAILED  $src/$name: $(head -c 200 "$DIR/err")"
    return
  fi
  if az keyvault secret set --vault-name "$TARGET" --name "$name" --subscription "$SUB" --file "$file" \
      --tags "copied-from=$src" >/dev/null 2>"$DIR/err"; then
    echo "ok      $TARGET/$name <- $src"
  else
    echo "FAILED  $TARGET/$name: $(head -c 200 "$DIR/err")"
  fi
  rm -f "$file"
}

# cftlib's AAT env file, at the version the chart's aatEnv.version names (CftlibExec.fetchAndSetAATSecrets).
copy rse-cft-lib aat-env 9965bd45e4b9480fbcef609a8a0151f3

# Work allocation (features: wa)
for name in s2s-secret-case-event-handler s2s-secret-workflow-api s2s-secret-task-monitor \
    s2s-secret-task-management-api wa-system-username wa-system-password wa-idam-client-secret; do
  copy wa-aat "$name"
done

# Hearings (features: hmc)
for name in hmc-cft-hearing-service-s2s-secret hmc-hmi-inbound-adapter-s2s-secret \
    idam-hmc-system-user-username idam-hmc-system-user-password idam-hmc-hmi-inbound-adapter-client-secret; do
  copy hmc-aat "$name"
done
