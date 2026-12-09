#!/usr/bin/env bash
# Run a production catalog publication from the owner's Mac when GitHub runners
# are unavailable. This runs the same steps as `catalog-publication.yml`
# (v2 games) and `one-piece-catalog.yml` (One Piece v1 publish and Firebase
# backup) with the same tools; it adds no publishing logic of its own.
#
#   Freeze:    publish_catalog_locally.sh freeze | check-freeze | thaw
#   v2:        publish_catalog_locally.sh yugioh|lorcana|magic|one-piece-v2|pokemon dry-run --asset-id ID
#              publish_catalog_locally.sh yugioh|lorcana|magic|one-piece-v2|pokemon publish --asset-id ID \
#                --approved-receipt DIR/receipt.json --approved-pointer SHA256
#   One Piece: publish_catalog_locally.sh one-piece dry-run --signed-run-id ID \
#                --reviewed-sha256 X --reviewed-envelope-sha256 Y --reviewed-manifest-sha256 Z
#              ... publish ... --approved-receipt DIR/receipt.json --approved-pointer SHA256
#
# Safeguards, as in Actions:
# - the signed input is downloaded from this repository and checked against its digests;
# - the tree is verified with the pinned keys, anchors and ancestry before any write;
# - `publish` requires the receipt of a successful dry run from the same commit,
#   byte-identical to a fresh one, and the approved pointer SHA-256;
# - R2 writes are immutable-first and pointer-last, conditional on the live
#   predecessor (`r2_catalog_publish.py`);
# - both hostnames, cache behaviour and (One Piece) the Firebase backup are verified;
# - evidence is kept under CATALOG_EVIDENCE_ROOT.
# Serialization: `publish` runs only under a verified GitHub write freeze and
# takes a local lock. `freeze` records, then disables, the production-writing
# workflows, and makes every environment holding production write credentials
# deny all deployments: its only branch rule is FREEZE_RULE, which contains
# `..` and so can match no Git ref, and administrators cannot bypass it. A
# GitHub run that starts during the freeze fails before it can read those
# credentials, so stuck or orphaned run records cannot block local publication.
# `thaw` restores the recorded environment settings and workflow states exactly.
#
# Secrets come from the login keychain and are never written to disk except
# the Firebase service account, which lives in a 0600 temporary file:
#   scanstash-r2-access-key-id, scanstash-r2-secret-access-key,
#   scanstash-cloudflare-cache-purge-token, scanstash-firebase-service-account (One Piece).
# Non-secret settings come from the `r2-catalog-production` environment variables.
set -euo pipefail
umask 077

REPO_SLUG=Razorback2424/CardScanner
STAGING_ORIGIN=https://catalog-staging.scan-stash.com
PRODUCTION_ORIGIN=https://catalog.scan-stash.com
# yugioh-catalog.yml no longer publishes, but its runs from before 2026-12-08
# still hold the price jobs and can be re-run for 30 days: keep it frozen and
# checked for started jobs until 2027-01-08.
WRITE_WORKFLOWS=(catalog-publication.yml one-piece-catalog.yml magic-catalog.yml pokemon-catalog.yml market-price-publication.yml
  yugioh-catalog.yml)
# Every workflow that uses a frozen environment, for the started-job check.
CREDENTIAL_WORKFLOWS=("${WRITE_WORKFLOWS[@]}" r2-rollback-readiness.yml r2-cache-verification.yml
  r2-catalog-connectivity.yml ios-release-gate.yml)
# The environments that hold R2, cache-purge or Firebase deploy credentials.
FROZEN_ENVIRONMENTS=(r2-catalog-production pokemon-catalog-production one-piece-catalog-production
  magic-catalog-production magic-catalog-production-auto)
FREEZE_RULE='local-publication-freeze..no-ref-matches'
SCRIPT_PATH=scripts/publish_catalog_locally.sh

die() { echo "publish_catalog_locally: $*" >&2; exit 1; }
evidence_root=${CATALOG_EVIDENCE_ROOT:-/Volumes/T7/CodexBuild/catalog-publication-evidence}
freeze_state="$evidence_root/.github-write-freeze"

environment_api() { echo "repos/$REPO_SLUG/environments/$1"; }
# D9: a freeze record is written whole or not at all. Each record is written
# before anything it describes is changed, so a missing record means nothing
# was changed yet and it is safe to record it again. A record that fails its
# check is never trusted as the original state.
write_record() {  # write_record <dest> <jq check> [JSON args]; reads JSON on stdin
  local dest=$1 check=$2 tmp
  shift 2
  tmp=$(mktemp "$dest.partial.XXXXXX")
  if ! cat > "$tmp" || ! jq -e "$check" "$tmp" --jsonargs "$@" >/dev/null 2>&1; then
    rm -f "$tmp"
    die "could not record $(basename "$dest") completely; nothing it describes was changed"
  fi
  mv "$tmp" "$dest"
}
WORKFLOW_RECORD_CHECK='type == "object" and length == $ARGS.positional[0] and all(.[]; type == "string" and length > 0)'
ENVIRONMENT_RECORD_CHECK='type == "object" and has("deployment_branch_policy") and has("branch_policies") and (.branch_policies | type == "array")'
require_record() {  # require_record <file> <jq check> [args]
  local file=$1 check=$2; shift 2
  jq -e "$check" "$file" --jsonargs "$@" >/dev/null 2>&1 \
    || die "$file is not a complete freeze record; restore the settings by hand before freezing again"
}
# R9: freeze, thaw and publish exclude each other through one lock.
lock=''
trap '[ -z "$lock" ] || rmdir "$lock"' EXIT
take_lock() {
  mkdir "$evidence_root/.production-lock" 2>/dev/null \
    || die "another local publication or freeze change holds $evidence_root/.production-lock"
  lock="$evidence_root/.production-lock"
}
# The restorable settings of an environment, normalized for exact comparison.
environment_settings() {
  local env=$1
  { gh api "$(environment_api "$env")"
    gh api "$(environment_api "$env")/deployment-branch-policies" --paginate --jq '.branch_policies[]' | jq -s .
  } | jq -sS '.[0] as $e | {
      can_admins_bypass: $e.can_admins_bypass,
      deployment_branch_policy: $e.deployment_branch_policy,
      wait_timer: ([$e.protection_rules[]? | select(.type == "wait_timer") | .wait_timer][0] // 0),
      prevent_self_review: ([$e.protection_rules[]? | select(.type == "required_reviewers") | .prevent_self_review][0] // false),
      reviewers: ([$e.protection_rules[]? | select(.type == "required_reviewers") | .reviewers[]
                   | {type, id: .reviewer.id}] | sort_by(.type, .id)),
      branch_policies: (.[1] | map({name, type}) | sort_by(.type, .name))}'
}
put_environment() {  # put_environment <env> <settings JSON>
  jq '{wait_timer, prevent_self_review, reviewers, deployment_branch_policy, can_admins_bypass}' <<<"$2" \
    | gh api -X PUT "$(environment_api "$1")" --input - >/dev/null
}
set_branch_policies() {  # set_branch_policies <env> <JSON array of {name,type}>
  local env=$1 wanted=$2 policies id
  jq -c '.[]' <<<"$wanted" | while read -r rule; do
    gh api "$(environment_api "$env")/deployment-branch-policies" --paginate --jq '.branch_policies[]' \
      | jq -e --argjson r "$rule" 'select(.name == $r.name and .type == $r.type)' >/dev/null \
      || jq -n --argjson r "$rule" '$r' | gh api -X POST "$(environment_api "$env")/deployment-branch-policies" --input - >/dev/null
  done
  policies=$(gh api "$(environment_api "$env")/deployment-branch-policies" --paginate --jq '.branch_policies[]' | jq -s .)
  for id in $(jq -r --argjson w "$wanted" '.[] | select(({name, type} | IN($w[])) | not) | .id' <<<"$policies"); do
    gh api -X DELETE "$(environment_api "$env")/deployment-branch-policies/$id"
  done
}
# A job that has started may already hold production credentials.
require_no_started_jobs() {
  local workflow run started
  for workflow in "${CREDENTIAL_WORKFLOWS[@]}"; do
    for run in $(gh api "repos/$REPO_SLUG/actions/workflows/$workflow/runs?per_page=50" \
        --jq '.workflow_runs[] | select(.status != "completed") | .id'); do
      started=$(gh api "repos/$REPO_SLUG/actions/runs/$run/jobs" --jq '.total_count')
      [ "$started" = 0 ] || die "unfinished run $run of $workflow has $started job(s); wait for it to finish"
    done
  done
}
check_freeze() {
  local workflow env state settings
  [ -d "$freeze_state" ] || die "no recorded GitHub write freeze; run \`$SCRIPT_PATH freeze\`"
  for workflow in "${WRITE_WORKFLOWS[@]}"; do
    state=$(gh api "repos/$REPO_SLUG/actions/workflows/$workflow" --jq .state)
    [ "$state" = disabled_manually ] || die "$workflow is $state, not disabled"
  done
  for env in "${FROZEN_ENVIRONMENTS[@]}"; do
    settings=$(environment_settings "$env")
    jq -e --arg rule "$FREEZE_RULE" '.can_admins_bypass == false
      and .deployment_branch_policy == {protected_branches: false, custom_branch_policies: true}
      and .branch_policies == [{name: $rule, type: "branch"}]' <<<"$settings" >/dev/null \
      || die "$env is not frozen: $(jq -c '{can_admins_bypass, deployment_branch_policy, branch_policies}' <<<"$settings")"
  done
  require_no_started_jobs
  echo "GitHub write freeze verified: ${#WRITE_WORKFLOWS[@]} workflows disabled, ${#FROZEN_ENVIRONMENTS[@]} environments deny every ref, no started jobs"
}

case "${1:-}" in
  freeze)
    mkdir -p "$freeze_state"
    take_lock
    # A state recorded by an earlier, interrupted freeze is kept: it is the original.
    if [ -f "$freeze_state/workflows.json" ]; then
      require_record "$freeze_state/workflows.json" "$WORKFLOW_RECORD_CHECK" "${#WRITE_WORKFLOWS[@]}"
    else
      for workflow in "${WRITE_WORKFLOWS[@]}"; do
        state=$(gh api "repos/$REPO_SLUG/actions/workflows/$workflow" --jq .state) || state=''
        jq -n --arg w "$workflow" --arg s "$state" '{($w): $s}'
      done | jq -sS add | write_record "$freeze_state/workflows.json" "$WORKFLOW_RECORD_CHECK" "${#WRITE_WORKFLOWS[@]}"
    fi
    for workflow in "${WRITE_WORKFLOWS[@]}"; do
      [ "$(gh api "repos/$REPO_SLUG/actions/workflows/$workflow" --jq .state)" = disabled_manually ] \
        || gh api -X PUT "repos/$REPO_SLUG/actions/workflows/$workflow/disable"
    done
    for env in "${FROZEN_ENVIRONMENTS[@]}"; do
      if [ -f "$freeze_state/$env.json" ]; then
        require_record "$freeze_state/$env.json" "$ENVIRONMENT_RECORD_CHECK"
      else
        settings=$(environment_settings "$env") || die "could not read $env; nothing was changed for it"
        write_record "$freeze_state/$env.json" "$ENVIRONMENT_RECORD_CHECK" <<<"$settings"
      fi
      frozen=$(jq '.can_admins_bypass = false
        | .deployment_branch_policy = {protected_branches: false, custom_branch_policies: true}' "$freeze_state/$env.json")
      put_environment "$env" "$frozen"
      set_branch_policies "$env" "$(jq -n --arg rule "$FREEZE_RULE" '[{name: $rule, type: "branch"}]')"
    done
    check_freeze
    exit 0 ;;
  check-freeze) check_freeze; exit 0 ;;
  thaw)
    [ -d "$freeze_state" ] || die "no recorded GitHub write freeze"
    take_lock
    require_record "$freeze_state/workflows.json" "$WORKFLOW_RECORD_CHECK" "${#WRITE_WORKFLOWS[@]}"
    # An environment without a record was never changed by an interrupted freeze.
    for env in "${FROZEN_ENVIRONMENTS[@]}"; do
      [ ! -f "$freeze_state/$env.json" ] || require_record "$freeze_state/$env.json" "$ENVIRONMENT_RECORD_CHECK"
    done
    for env in "${FROZEN_ENVIRONMENTS[@]}"; do
      [ -f "$freeze_state/$env.json" ] || continue
      original=$(cat "$freeze_state/$env.json")
      set_branch_policies "$env" "$(jq '.branch_policies' <<<"$original")"
      put_environment "$env" "$original"
      [ "$(environment_settings "$env")" = "$(jq -S . <<<"$original")" ] || die "$env did not return to its recorded settings"
    done
    for workflow in $(jq -r 'to_entries[] | select(.value == "active") | .key' "$freeze_state/workflows.json"); do
      gh api -X PUT "repos/$REPO_SLUG/actions/workflows/$workflow/enable"
    done
    for workflow in "${WRITE_WORKFLOWS[@]}"; do
      [ "$(gh api "repos/$REPO_SLUG/actions/workflows/$workflow" --jq .state)" = "$(jq -r --arg w "$workflow" '.[$w]' "$freeze_state/workflows.json")" ] \
        || die "$workflow did not return to its recorded state"
    done
    mv "$freeze_state" "$evidence_root/github-write-freeze-thawed-$(date -u +%Y%m%dT%H%M%SZ)"
    echo "GitHub write freeze lifted; environments and workflows match their recorded settings"
    exit 0 ;;
esac

[ "$#" -ge 2 ] || die "usage: see the header of $SCRIPT_PATH"
game=$1 operation=$2; shift 2
case "$game" in yugioh|lorcana|magic|one-piece|one-piece-v2|pokemon) ;; *) die "unsupported game $game" ;; esac
case "$operation" in dry-run|publish) ;; *) die "operation must be dry-run or publish" ;; esac
asset_id='' signed_run_id='' reviewed_sha='' reviewed_envelope='' reviewed_manifest='' approved_receipt='' approved_pointer=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --asset-id) asset_id=$2 ;;
    --signed-run-id) signed_run_id=$2 ;;
    --reviewed-sha256) reviewed_sha=$2 ;;
    --reviewed-envelope-sha256) reviewed_envelope=$2 ;;
    --reviewed-manifest-sha256) reviewed_manifest=$2 ;;
    --approved-receipt) approved_receipt=$2 ;;
    --approved-pointer) approved_pointer=$2 ;;
    *) die "unknown option $1" ;;
  esac
  shift 2
done

repo=$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)
cd "$repo"
lock='' service_account='' staged=0
cleanup() {
  [ -z "$service_account" ] || rm -f "$service_account"
  [ "$staged" = 0 ] || rm -rf "$repo/publisher/site" "$repo/publisher/price-readback"
  [ -z "$lock" ] || rmdir "$lock"
}
trap cleanup EXIT
git fetch --quiet origin main
[ -z "$(git status --porcelain)" ] || die "the checkout must be clean"
extra=$(git diff --name-only origin/main HEAD | grep -vx "$SCRIPT_PATH" || true)
[ -z "$extra" ] || die "the checkout must match origin/main apart from $SCRIPT_PATH"
commit=$(git rev-parse HEAD)

mkdir -p "$evidence_root"
work="$evidence_root/$game-$operation-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir "$work"
exec > >(tee "$work/run.log") 2>&1
echo "== $game $operation from $commit, evidence in $work"

if [ "$operation" = publish ]; then
  take_lock
  check_freeze
  [[ "$approved_pointer" =~ ^[a-f0-9]{64}$ ]] || die "--approved-pointer is required"
  [ -f "$approved_receipt" ] || die "--approved-receipt is required"
  approved_dir=$(dirname "$approved_receipt")
  jq -e '.operation == "dry-run" and .result == "success"' "$approved_dir/run.json" >/dev/null \
    || die "the approved receipt is not from a successful dry run"
  [ "$(jq -r .commit "$approved_dir/run.json")" = "$commit" ] || die "the approved dry run used another commit"
fi

secret() { security find-generic-password -s "$1" -w 2>/dev/null || die "keychain item $1 is missing"; }
# Keychain returns a multi-line value (the service-account JSON) hex-encoded.
json_secret() {
  secret "$1" | python3 -c 'import sys, json
raw = sys.stdin.read().strip()
try: json.loads(raw)
except ValueError: raw = bytes.fromhex(raw).decode()
assert json.loads(raw)["project_id"] == "scanstash-catalog-prod", "wrong Firebase project"
sys.stdout.write(raw)' || die "keychain item $1 is not the scanstash-catalog-prod service account"
}
setting() { gh api "repos/$REPO_SLUG/environments/r2-catalog-production/variables/$1" --jq .value; }
export R2_ACCOUNT_ID R2_BUCKET_NAME
R2_ACCOUNT_ID=$(setting R2_ACCOUNT_ID); R2_BUCKET_NAME=$(setting R2_BUCKET_NAME)
[[ "$R2_ACCOUNT_ID" =~ ^[a-f0-9]{32}$ ]] || die "R2_ACCOUNT_ID is malformed"
[ "$R2_BUCKET_NAME" = scanstash-catalog-prod ] || die "unexpected bucket"
# Use only the R2 keys below, never the Mac's own AWS profile or config.
unset AWS_PROFILE AWS_SESSION_TOKEN
export AWS_CONFIG_FILE=/dev/null AWS_SHARED_CREDENTIALS_FILE=/dev/null
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
AWS_ACCESS_KEY_ID=$(secret scanstash-r2-access-key-id)
AWS_SECRET_ACCESS_KEY=$(secret scanstash-r2-secret-access-key)
if [ "$operation" = publish ]; then
  export CLOUDFLARE_ZONE_ID CLOUDFLARE_CACHE_PURGE_TOKEN CLOUDFLARE_CACHE_ENFORCE=true
  CLOUDFLARE_ZONE_ID=$(setting CLOUDFLARE_ZONE_ID)
  CLOUDFLARE_CACHE_PURGE_TOKEN=$(secret scanstash-cloudflare-cache-purge-token)
fi
account_sha=$(printf '%s' "$R2_ACCOUNT_ID" | shasum -a 256 | cut -d' ' -f1)

finish() {
  jq -nS --arg commit "$commit" --arg operation "$operation" --arg game "$game" \
    --arg finishedAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{$commit, $operation, $game, $finishedAt, result: "success"}' > "$work/run.json"
  [ "$operation" = dry-run ] || cmp "$approved_receipt" "$work/receipt.json"
  echo "== $game $operation passed"; jq . "$work/receipt.json"
}

require_approval() {
  [ "$operation" = publish ] || return 0
  jq -e --arg approved "$approved_pointer" '.pointerSHA256 == $approved' "$work/receipt.json" >/dev/null \
    || die "the approved pointer does not match this candidate"
  cmp "$approved_receipt" "$work/receipt.json" || die "the candidate differs from the approved dry run"
}

readback() {  # readback <namespace> <expected pointer file>
  local origin suffix
  for origin in "$STAGING_ORIGIN" "$PRODUCTION_ORIGIN"; do
    for suffix in '' "?r2v=$(uuidgen)"; do
      curl --silent --show-error --fail --retry 3 --max-time 30 --max-filesize 52428800 \
        "$origin/$1/current.json$suffix" -o "$work/readback.json"
      cmp "$2" "$work/readback.json"
    done
  done
  shasum -a 256 "$2" > "$work/readback-sha256.txt"
}

if [ "$game" != one-piece ]; then
  # catalog-publication.yml
  if [ "$game" = one-piece-v2 ]; then game=one-piece; fi
  [[ "$asset_id" =~ ^[0-9]+$ ]] || die "--asset-id is required"
  asset_api="repos/$REPO_SLUG/releases/assets/$asset_id"
  gh api "$asset_api" | jq -e --arg name "$game-v2-candidate.zip" '
    .state == "uploaded" and .name == $name and .size > 0 and .size <= 83886080
    and (.digest | test("^sha256:[a-f0-9]{64}$"))' > /dev/null || die "asset $asset_id is not a $game candidate"
  digest=$(gh api "$asset_api" --jq .digest)
  gh api "$asset_api" -H 'Accept: application/octet-stream' > "$work/candidate.zip"
  printf '%s  %s\n' "${digest#sha256:}" "$work/candidate.zip" | shasum -a 256 -c
  python3 scripts/publish_catalog.py "$game" unpack "$work/candidate.zip" "$work/candidate"
  bash scripts/build_yugioh_publisher.sh "$work/catalog-publisher"
  metadata="$work/candidate/catalog-publish-metadata.json"
  revision=$(jq -er .revision "$metadata")
  python3 scripts/publish_catalog.py "$game" verify --site "$work/candidate/site" \
    --publisher "$work/catalog-publisher" --expected-revision "$revision"
  jq -nS --arg game "$game" --arg assetId "$asset_id" --arg bucket "$R2_BUCKET_NAME" \
    --arg accountSHA256 "$account_sha" \
    --arg archiveSHA256 "$(shasum -a 256 "$work/candidate.zip" | cut -d' ' -f1)" \
    --arg metadataSHA256 "$(shasum -a 256 "$metadata" | cut -d' ' -f1)" \
    --arg pointerSHA256 "$(jq -er .pointerSHA256 "$metadata")" --argjson revision "$revision" \
    '{$game, $assetId, $bucket, $accountSHA256, $archiveSHA256, $metadataSHA256, $pointerSHA256, $revision}' \
    > "$work/receipt.json"
  require_approval
  args=(); [ "$operation" = dry-run ] && args=(--dry-run)
  python3 scripts/publish_catalog.py "$game" publish --site "$work/candidate/site" \
    --metadata "$metadata" --public-base "$STAGING_ORIGIN" \
    --publisher "$work/catalog-publisher" --require-cache-verification \
    --cache-report "$work/cache-report.json" ${args[@]+"${args[@]}"}
  if [ "$operation" = publish ]; then
    jq -e '.originVerified == true and .cacheStatus == "passed"' "$work/cache-report.json"
    readback "$game/v2" "$work/candidate/site/$game/v2/current.json"
  fi
  finish
  exit 0
fi

# one-piece-catalog.yml: publish-reviewed-artifact
[[ "$signed_run_id" =~ ^[0-9]+$ ]] || die "--signed-run-id is required"
for digest in "$reviewed_sha" "$reviewed_envelope" "$reviewed_manifest"; do
  [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || die "reviewed digests are required"
done
gh api "repos/$REPO_SLUG/actions/runs/$signed_run_id" | jq -e '
  .path == ".github/workflows/one-piece-catalog.yml" and
  .head_branch == "main" and .event == "workflow_dispatch" and .conclusion == "success"' >/dev/null \
  || die "run $signed_run_id is not a successful signing run on main"
artifact="$work/one-piece-reviewed-artifact"
gh run download "$signed_run_id" -R "$REPO_SLUG" --name "one-piece-signed-artifact-$signed_run_id" --dir "$artifact"
envelope="$artifact/release-envelope.json"
printf '%s  %s\n' "$reviewed_envelope" "$envelope" "$reviewed_manifest" "$artifact/verified-manifest.json" \
  | shasum -a 256 -c -
inputs="$work/one-piece-hosting-inputs"
revision=$(python3 scripts/prepare_one_piece_hosting.py --artifact "$artifact" \
  --output-dir "$inputs" --bootstrap false --origin "$STAGING_ORIGIN" --one-piece-only)
python3 scripts/one_piece_pinned_keys.py Config/OnePieceCatalogProduction.xcconfig "$work/one-piece-app-pinned-keys.json"
swift run --package-path OnePieceCatalogCore --scratch-path "$work/swift-build" one-piece-catalog-publisher verify \
  --input "$envelope" --trusted-keys "$work/one-piece-app-pinned-keys.json" \
  --reviewed-payload-sha256 "$reviewed_sha" --previous "$inputs/one-piece-predecessor.json" \
  --manifest "$work/one-piece-verified-manifest.json"
cmp "$work/one-piece-verified-manifest.json" "$artifact/verified-manifest.json"
candidate="$work/r2-catalog-candidate"
destination="$candidate/site/one-piece/v1"
mkdir -p "$destination/releases/$revision"
cp "$envelope" "$destination/releases/$revision/catalog-release.json"
cp "$envelope" "$destination/current.json"
python3 scripts/market_price_feeds.py write-catalog-scopes --site-root "$candidate/site" --game one-piece
previous_revision=$(jq -er .previousRevision "$artifact/verified-manifest.json")
python3 scripts/r2_catalog_publish.py --site "$candidate/site" \
  --write-catalog-metadata "$candidate/catalog-publish-metadata.json" \
  --namespace one-piece/v1 --revision "$revision" \
  --previous-revision "$previous_revision" --previous-pointer "$inputs/one-piece-predecessor.json"
bash scripts/verify_pokemon_catalog_hosting_config.sh
jq -nS --arg game one-piece --arg signedRunId "$signed_run_id" --arg bucket "$R2_BUCKET_NAME" \
  --arg accountSHA256 "$account_sha" --arg reviewedSHA256 "$reviewed_sha" \
  --arg envelopeSHA256 "$reviewed_envelope" --arg manifestSHA256 "$reviewed_manifest" \
  --arg metadataSHA256 "$(shasum -a 256 "$candidate/catalog-publish-metadata.json" | cut -d' ' -f1)" \
  --arg pointerSHA256 "$(shasum -a 256 "$destination/current.json" | cut -d' ' -f1)" \
  --argjson revision "$revision" --argjson previousRevision "$previous_revision" \
  '{$game, $signedRunId, $bucket, $accountSHA256, $reviewedSHA256, $envelopeSHA256, $manifestSHA256,
    $metadataSHA256, $pointerSHA256, $revision, $previousRevision}' > "$work/receipt.json"
require_approval

# publish-r2-catalog
args=(); [ "$operation" = dry-run ] && args=(--dry-run)
python3 scripts/r2_catalog_publish.py --primary-catalog one-piece/v1 \
  --catalog-metadata "$candidate/catalog-publish-metadata.json" --site "$candidate/site" \
  --public-base "$STAGING_ORIGIN" --cache-report "$work/one-piece-cache-verification.json" \
  --verify-all ${args[@]+"${args[@]}"}
list_r2=(aws --endpoint-url "https://$R2_ACCOUNT_ID.r2.cloudflarestorage.com" --cli-connect-timeout 10
  --cli-read-timeout 60 --no-cli-pager --output json s3api list-objects-v2 --bucket "$R2_BUCKET_NAME")
AWS_DEFAULT_REGION=auto "${list_r2[@]}" --prefix market-prices/v2/verified-builds/ --query 'Contents[].Key' \
  > "$work/r2-verified-builds.json"
AWS_DEFAULT_REGION=auto "${list_r2[@]}" --prefix market-prices/v2/builds/ --delimiter / \
  --query 'CommonPrefixes[].Prefix' > "$work/r2-legacy-inventory.json"
if [ "$operation" = publish ]; then
  jq -e '.cacheStatus == "passed"' "$work/one-piece-cache-verification.json"
  readback one-piece/v1 "$destination/current.json"
fi

# backup-firebase-catalog: restore the complete verified site from R2 into the
# Firebase public directory, confirm parity, then (publish) deploy and verify.
site=publisher/site
staged=1
export CATALOG_RESTORE_CACHE_WORK="$work/r2-catalog-pointers"
PREFER_R2_PRICE_HISTORY=true python3 scripts/catalog_hosting_cache.py prepare --origin "$STAGING_ORIGIN" \
  --site "$site" --cache "$work/r2-catalog-cache" --work "$CATALOG_RESTORE_CACHE_WORK"
PREFER_R2_PRICE_HISTORY=true bash scripts/restore_catalog_hosting_site.sh \
  "$CATALOG_RESTORE_CACHE_WORK/pokemon-current.json" \
  "$CATALOG_RESTORE_CACHE_WORK/magic-current.json" "$site" "$STAGING_ORIGIN" \
  PokemonCatalogCore Config/PokemonCatalogProduction.xcconfig \
  MagicCatalogCore Config/MagicCatalogProduction.xcconfig \
  "$CATALOG_RESTORE_CACHE_WORK/one-piece-current.json" \
  OnePieceCatalogCore Config/OnePieceCatalogProduction.xcconfig \
  "$CATALOG_RESTORE_CACHE_WORK/yugioh-current.json"
if [ "$operation" = publish ]; then
  test -f "$site/one-piece/v1/releases/$revision/catalog-release.json"
fi
bash scripts/verify_pokemon_catalog_hosting_config.sh
python3 scripts/catalog_hosting_cache.py confirm --origin "$STAGING_ORIGIN" --site "$site" --work "$CATALOG_RESTORE_CACHE_WORK"
python3 scripts/catalog_hosting_cache.py confirm-r2-scopes --site "$site"
inventory="$work/r2-verified-builds.json"
[ -f "$site/market-prices/v2/history.json" ] || inventory="$work/r2-legacy-inventory.json"
python3 -u scripts/market_price_rollback.py sync-r2 --site-root "$site" --r2-inventory "$inventory" \
  --state-file "$work/firebase-v2-deploy-state.json"
if [ "$operation" = publish ]; then
  # R9: the 0600 credential file lives in the per-user temporary directory,
  # never beside the persistent evidence, so a crash cannot leave it there.
  service_account=$(mktemp "${TMPDIR:-/tmp}/firebase-service-account.XXXXXX")
  json_secret scanstash-firebase-service-account > "$service_account"
  export GOOGLE_APPLICATION_CREDENTIALS="$service_account"
  firebase target:apply hosting production scanstash-catalog-prod --project scanstash-catalog-prod
  firebase deploy --only hosting:production --project scanstash-catalog-prod --non-interactive
  python3 scripts/catalog_hosting_cache.py verify-firebase-catalogs --site "$site" \
    --namespace one-piece/v1 --revision "$revision"
  python3 - <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, 'scripts')
from market_price_feeds import NAMESPACE, restore
destination = Path('publisher/price-readback')
assert restore(destination, require_fresh=False, require_present=True)
expected = Path('publisher/site') / NAMESPACE / 'index.json'
assert (destination / NAMESPACE / 'index.json').read_bytes() == expected.read_bytes()
PY
  python3 -u scripts/market_price_rollback.py verify --site-root "$site" \
    --state-file "$work/firebase-v2-deploy-state.json" --firebase-site scanstash-catalog-prod \
    --service-account "$service_account"
  python3 scripts/market_price_rollback.py confirm-primary --site-root "$site"
  python3 scripts/catalog_hosting_cache.py confirm --origin "$STAGING_ORIGIN" --site "$site" --work "$CATALOG_RESTORE_CACHE_WORK"
  python3 scripts/rollback_readiness.py --r2-origin "$STAGING_ORIGIN" \
    --firebase-origin https://scanstash-catalog-prod.web.app --rollback-hostname catalog.scan-stash.com \
    --site-root "$site" --firebase-project scanstash-catalog-prod --firebase-site scanstash-catalog-prod \
    --service-account "$service_account" --quota-mode "$(gh variable get FIREBASE_QUOTA_MODE -R "$REPO_SLUG" 2>/dev/null || echo advisory)" \
    --report "$work/rollback-readiness.json" --summary "$work/rollback-readiness.md"
fi
finish
