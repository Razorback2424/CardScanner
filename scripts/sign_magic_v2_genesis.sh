#!/usr/bin/env bash
# Build, sign and pack Magic v2 revision 1 (the genesis revision the app bundles).
#
#   sign_magic_v2_genesis.sh SOURCE OUTPUT
#
# SOURCE is a capture_magic_source.py directory. OUTPUT must not exist. Reads
# MAGIC_CATALOG_SIGNING_KEY (base64url raw Ed25519 key) and MAGIC_CATALOG_KEY_ID,
# and accepts the key only if it matches the pin in
# Config/MagicCatalogProduction.xcconfig (MAGIC_CATALOG_PIN_FILE overrides it for
# rehearsals with a throwaway key). Uploads nothing. OUTPUT holds:
#   site/  signed pointer, manifest and shards, for a later --sharded-genesis publish
#   seed/  the packed copy to commit as the app's bundled Magic catalog
#   build-report.json, descriptors.json
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_dir="${1:?Provide the Magic source capture directory}"
output="${2:?Provide a new output directory}"
: "${MAGIC_CATALOG_SIGNING_KEY:?Set MAGIC_CATALOG_SIGNING_KEY}"
: "${MAGIC_CATALOG_KEY_ID:?Set MAGIC_CATALOG_KEY_ID}"
# Names the review that approved this revision, e.g. magic-genesis-<GitHub run ID>.
: "${MAGIC_CATALOG_REVIEW_ID:?Set MAGIC_CATALOG_REVIEW_ID}"
[ ! -e "$output" ] || { echo "Output already exists: $output" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$output"
site="$output/site"

# Publishers: the Magic core for set descriptors, the shared v2 tool for signing.
swift build -c release --package-path "$repo/MagicCatalogCore" >/dev/null
magic_publisher="$(swift build -c release --package-path "$repo/MagicCatalogCore" --show-bin-path)/magic-catalog-publisher"
bash "$repo/scripts/build_yugioh_publisher.sh" "$work/catalog-publisher"

captured_at="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["updated_at"])' "$source_dir/receipt.json")"
"$magic_publisher" describe-paper-sets --input "$source_dir/sets.json" --generated-at "$captured_at" \
  > "$output/descriptors.json"
python3 "$repo/scripts/build_magic_catalog.py" --source "$source_dir" --descriptors "$output/descriptors.json" \
  --revision 1 --output "$site" --report "$output/build-report.json"
python3 "$repo/scripts/catalog_release_preflight.py" --game magic-v2 --tree "$site"

# The builder writes a bundled candidate; the genesis revision is signed as approved.
MAGIC_CATALOG_REVIEW_ID="$MAGIC_CATALOG_REVIEW_ID" python3 - "$site/manifest.json" "$repo/scripts" <<'PY'
import json, os, sys
sys.path.insert(0, sys.argv[2])
from catalog_sharding import canonical_bytes
path = sys.argv[1]
manifest = json.load(open(path))
if manifest["status"] != "bundled" or manifest["revision"] != 1 or manifest.get("parentRevision") is not None:
    raise SystemExit("Expected an unsigned bundled Magic revision 1")
manifest["status"] = "approved"
manifest["reviewID"] = os.environ["MAGIC_CATALOG_REVIEW_ID"]
open(path, "wb").write(canonical_bytes(manifest))
PY

# Key material stays in the scratch directory; only the public pin is read from the repository.
python3 - "${MAGIC_CATALOG_PIN_FILE:-$repo/Config/MagicCatalogProduction.xcconfig}" "$work" <<'PY'
import base64, json, os, sys
def decode(value):
    return base64.urlsafe_b64decode(value + "=" * (-len(value) % 4))
pins = {}
for line in open(sys.argv[1]):
    if line.startswith("MAGIC_CATALOG_PINNED_KEYS"):
        for entry in line.split("=", 1)[1].strip().split(";"):
            key_id, public = entry.strip().split(":", 1)
            pins[key_id] = base64.b64encode(decode(public)).decode()
key_id = os.environ["MAGIC_CATALOG_KEY_ID"]
if key_id not in pins:
    raise SystemExit(f"MAGIC_CATALOG_KEY_ID {key_id} is not pinned in MagicCatalogProduction.xcconfig")
private = decode(os.environ["MAGIC_CATALOG_SIGNING_KEY"].strip())
if len(private) != 32:
    raise SystemExit("MAGIC_CATALOG_SIGNING_KEY is not a 32-byte base64url key")
key_path = os.path.join(sys.argv[2], "signing-key")
with os.fdopen(os.open(key_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as handle:
    handle.write(private)
json.dump({key_id: pins[key_id]}, open(os.path.join(sys.argv[2], "keys.json"), "w"))
PY

# sign-v2 refuses a key that does not match the pinned public key.
"$work/catalog-publisher" sign-v2 --keys "$work/keys.json" --expected-game magic --require-production-key true \
  --genesis true --manifest "$site/manifest.json" --key-id "$MAGIC_CATALOG_KEY_ID" \
  --private-key-file "$work/signing-key" --site-root "$site" >/dev/null
rm -f "$work/signing-key"
"$work/catalog-publisher" verify-v2 --keys "$work/keys.json" --expected-game magic --require-production-key true \
  --genesis true --site-root "$site" --expected-revision 1 >/dev/null

# The seed carries the signed manifest envelope in place of the unsigned one.
manifest_path="$(python3 -c '
import base64, json, sys
pointer = json.load(open(sys.argv[1]))
print(json.loads(base64.urlsafe_b64decode(pointer["payload"] + "=" * (-len(pointer["payload"]) % 4)))["manifestPath"])
' "$site/magic/v2/current.json")"
cp "$site/$manifest_path" "$site/manifest.json"
python3 "$repo/scripts/magic_catalog_seed.py" pack "$site" "$output/seed"
python3 "$repo/scripts/magic_catalog_seed.py" verify "$output/seed" --work-dir "$work"
rm -f "$site/manifest.json"
echo "Signed Magic v2 revision 1 with $MAGIC_CATALOG_KEY_ID; seed at $output/seed"
