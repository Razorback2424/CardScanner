#!/usr/bin/env bash
# Sign and pack the reviewed v2 candidates named in
# docs/plans/offline-catalog-production-handoff.md, on the owner's Mac.
#
#   YGO_PRODUCTION_KEY_RAW=<path> LORCANA_PRODUCTION_KEY_RAW=<path> \
#     ONE_PIECE_V2_PRODUCTION_KEY_RAW=<path> POKEMON_V2_PRODUCTION_KEY_RAW=<path> \
#     bash scripts/sign-and-pack.sh yugioh lorcana one-piece pokemon
#
# Each game takes the raw 32-byte Ed25519 private-key file for its pinned
# production key. The key never enters the checkout or the candidate
# directory; the signer derives the public key and requires it to match
# the pin on `main`. The script works from a detached worktree of
# `origin/main`, so the caller's own checkout and uncommitted changes are
# never used. Nothing here uploads or publishes.
set -euo pipefail
umask 077

[ "$#" -gt 0 ] || { echo "usage: $0 yugioh|yugioh-revision-4|lorcana|one-piece|pokemon|pokemon-revision-2|pokemon-revision-3|pokemon-revision-4 [...]" >&2; exit 2; }
for game in "$@"; do
  case "$game" in
    yugioh|yugioh-revision-4) : "${YGO_PRODUCTION_KEY_RAW:?Set YGO_PRODUCTION_KEY_RAW to the existing raw private-key path}" ;;
    lorcana) : "${LORCANA_PRODUCTION_KEY_RAW:?Set LORCANA_PRODUCTION_KEY_RAW to the owner-held raw key path}" ;;
    one-piece) : "${ONE_PIECE_V2_PRODUCTION_KEY_RAW:?Set ONE_PIECE_V2_PRODUCTION_KEY_RAW to the new owner-held v2 key path}" ;;
    pokemon|pokemon-revision-2|pokemon-revision-3|pokemon-revision-4) : "${POKEMON_V2_PRODUCTION_KEY_RAW:?Set POKEMON_V2_PRODUCTION_KEY_RAW to the owner-held v2 key path}" ;;
    *) echo "Unsupported game: $game" >&2; exit 2 ;;
  esac
done

handoff=/Volumes/T7/CodexBuild/ScanStash-offline-handover-20261207
repo="$(git -C "$(dirname "${BASH_SOURCE[0]:-$0}")" rev-parse --show-toplevel 2>/dev/null || pwd)"
git -C "$repo" fetch --quiet origin main
checkout=$(mktemp -d "$handoff/main-checkout.XXXXXXXX")
git -C "$repo" worktree add --quiet --detach "$checkout" "${SIGN_AND_PACK_REF:-origin/main}"
trap 'git -C "$repo" worktree remove --force "$checkout" >/dev/null 2>&1 || true' EXIT
cd "$checkout"
# Bash runs the functions of the invoked file, not the checkout's copy.
cmp -s "$repo/scripts/sign-and-pack.sh" scripts/sign-and-pack.sh || {
  echo "This sign-and-pack.sh differs from origin/main's. Update the checkout ($repo) and rerun." >&2
  exit 1
}
echo "Signing from main $(git rev-parse --short HEAD)"
publisher=$(mktemp -d "$handoff/publisher.XXXXXXXX")/catalog-publisher
bash scripts/build_yugioh_publisher.sh "$publisher"
summary=()

sign_yugioh() {
  local review=$handoff/yugioh-revision-3-draft
  local parent=/Volumes/T7/CodexBuild/YuGiOh-v2-rev2-rehearsal
  local work; work=$(mktemp -d "$review/production.XXXXXXXX")
  local pointer=b7ea2632c4e24ca752fba64a96e9a6fae9f0bf8fbe8e741310ef03bf8b343a17
  local parent_manifest=1397e0dcc2d9a3200c4950f69bbb147b09e23fd5fed264d15982ff08e82874a8
  printf '%s  %s\n' \
    ea31407618783a4a3edd0486baf6c72652740ace38a4c45f06c2e4fabb233f37 "$review/unsigned/manifest.json" \
    cc42abecc9b2e14bb0714c4181dbcafc48d43bb90428a37b1d71ac8d99c48ab7 "$review/catalog.json" \
    5e57fcc0df7d9011c6c1934b7fbb2ef53313f4fcdd2324906cef9d43353dc5c4 "$parent/trusted-v1-seed.json" \
    "$pointer" "$parent/site/yugioh/v2/current.json" \
    "$parent_manifest" "$parent/site/yugioh/v2/manifests/$parent_manifest.json" | shasum -a 256 -c
  python3 scripts/catalog_parity.py yugioh --before "$review/catalog.json" --after "$review/unsigned"
  # The live revision 2 must still be the predecessor on both hostnames.
  for host in catalog.scan-stash.com catalog-staging.scan-stash.com; do
    curl -fsS "https://$host/yugioh/v2/current.json" -o "$work/$host-current.json"
    cmp "$work/$host-current.json" "$parent/site/yugioh/v2/current.json"
  done
  cp -R "$parent/site" "$work/site"
  cp -R "$review/unsigned/yugioh/v2/shards/." "$work/site/yugioh/v2/shards/"
  python3 scripts/publish_catalog.py yugioh keys "$work/public-keys.json"
  "$publisher" sign-v2 --expected-game yugioh --require-production-key true \
    --keys "$work/public-keys.json" --manifest "$review/unsigned/manifest.json" \
    --bundle "$parent/trusted-v1-seed.json" --bundled-anchor "$parent_manifest" \
    --key-id yugioh-production-2026-12-06-01 --private-key-file "$YGO_PRODUCTION_KEY_RAW" \
    --site-root "$work/site"
  cmp "$work/site/yugioh/v2/previous.json" "$parent/site/yugioh/v2/current.json"
  # Verifies against the seed anchors and, separately, the pinned revision 1
  # anchor, then runs the held-printing compatibility check.
  python3 scripts/publish_catalog.py yugioh verify --site "$work/site" --expected-revision 3 \
    --publisher "$publisher"
  python3 scripts/r2_catalog_publish.py --site "$work/site" \
    --write-catalog-metadata "$work/catalog-publish-metadata.json" --namespace yugioh/v2 \
    --revision 3 --previous-revision 2 --previous-pointer "$work/site/yugioh/v2/previous.json"
  python3 scripts/publish_catalog.py yugioh pack "$work/site" "$work/catalog-publish-metadata.json" \
    "$work/yugioh-v2-candidate.zip"
  summary+=("yugioh  $work")
  shasum -a 256 "$work/site/yugioh/v2/current.json" "$work/yugioh-v2-candidate.zip"
}

sign_lorcana() {
  local review=$handoff/lorcana-revision-1-preflight
  local work; work=$(mktemp -d "$review/production.XXXXXXXX")
  local seed=TradingCardScanner/LorcanaCatalogSeed
  local anchor; anchor=$(python3 scripts/lorcana_catalog_v2.py anchor --seed-dir "$seed")
  test "$anchor" = d9244804bcbd37c1a55576c50e48e35e83c80bfc7268e3677cdb8bba09095a41
  printf '%s  %s\n' \
    0aaaf19a5257d9d0967f96f7642e82c759930415469cea3187f0a676dd987941 \
    "$review/unsigned/manifest.json" | shasum -a 256 -c
  python3 scripts/catalog_parity.py lorcana --before "$seed" --after "$review/unsigned"
  cp -R "$review/unsigned" "$work/site"
  python3 scripts/publish_catalog.py lorcana keys "$work/public-keys.json"
  "$publisher" sign-v2 --expected-game lorcana --require-production-key true \
    --keys "$work/public-keys.json" --manifest "$review/unsigned/manifest.json" \
    --bundled-anchor "$anchor" --key-id lorcana-production-2026-12-07-01 \
    --private-key-file "$LORCANA_PRODUCTION_KEY_RAW" --site-root "$work/site"
  python3 scripts/publish_catalog.py lorcana verify --site "$work/site" --expected-revision 1 \
    --publisher "$publisher"
  python3 scripts/r2_catalog_publish.py --site "$work/site" \
    --write-catalog-metadata "$work/catalog-publish-metadata.json" --namespace lorcana/v2 --revision 1
  python3 scripts/publish_catalog.py lorcana pack "$work/site" "$work/catalog-publish-metadata.json" \
    "$work/lorcana-v2-candidate.zip"
  summary+=("lorcana $work")
  shasum -a 256 "$work/site/lorcana/v2/current.json" "$work/lorcana-v2-candidate.zip"
}

sign_one-piece() {
  local review=$handoff/one-piece-v2-revision-1-preflight
  local work; work=$(mktemp -d "$review/production.XXXXXXXX")
  local release=TradingCardScanner/OnePieceCatalogSeed/one-piece-catalog-release.json
  # The final signed v1 release, the C2 baseline the app bundles.
  printf '%s  %s\n' \
    5fe6bcd0a2e48110191849e81becf301a2cf1a4abd758e9cb18658d3a64a5809 "$release" \
    43f7bba3adcdf3f76296409951480662f29fd91d6c02cf388fde1806e43f8f80 "$review/unsigned/manifest.json" \
    | shasum -a 256 -c
  local anchor; anchor=$(python3 -c 'import sys; sys.path.insert(0, "scripts"); import publish_catalog as p
print(p.one_piece_anchors(False)[0][1])')
  test "$anchor" = b2c8f414879c16822dab7cef4e93d00d1a18c9d3c8b2936ad3f49019cc1e0ed1
  python3 scripts/catalog_parity.py one-piece --before "$release" --after "$review/unsigned"
  cp -R "$review/unsigned" "$work/site"
  # Refuses an empty pin and any reuse of the v1 production key.
  python3 scripts/publish_catalog.py one-piece keys "$work/public-keys.json"
  "$publisher" sign-v2 --expected-game one-piece --require-production-key true \
    --keys "$work/public-keys.json" --manifest "$review/unsigned/manifest.json" \
    --bundled-anchor "$anchor" --key-id one-piece-production-v2-2026-12-08-01 \
    --private-key-file "$ONE_PIECE_V2_PRODUCTION_KEY_RAW" --site-root "$work/site"
  python3 scripts/publish_catalog.py one-piece verify --site "$work/site" --expected-revision 1 \
    --publisher "$publisher"
  # one-piece/v2 is a scoped namespace: the metadata step refuses a site without
  # a price scope bound to this signed pointer and revision.
  python3 scripts/market_price_feeds.py write-catalog-scopes --site-root "$work/site" \
    --game one-piece --namespace one-piece/v2
  python3 scripts/r2_catalog_publish.py --site "$work/site" \
    --write-catalog-metadata "$work/catalog-publish-metadata.json" --namespace one-piece/v2 --revision 1
  python3 scripts/publish_catalog.py one-piece pack "$work/site" "$work/catalog-publish-metadata.json" \
    "$work/one-piece-v2-candidate.zip"
  summary+=("one-piece $work")
  shasum -a 256 "$work/site/one-piece/v2/current.json" "$work/one-piece-v2-candidate.zip"
}

sign_pokemon() {
  local review=$handoff/pokemon-v2-revision-1-preflight
  local work; work=$(mktemp -d "$review/production.XXXXXXXX")
  # The final signed v1 release, revision 26, is the C3 baseline the app bundles.
  printf '%s  %s\n' \
    85a91ac575b49da21e787852d81b35bd3eea1be1536aeab78fed4973700af715 "$review/unsigned/manifest.json" \
    | shasum -a 256 -c
  local anchor; anchor=$(python3 -c 'import sys; sys.path.insert(0, "scripts"); import publish_catalog as p
print(p.pokemon_anchors(False)[0][1])')
  test "$anchor" = b2009131397ae771508f7ebff5112c8c121a3441011fa806a4d734fc501f162b
  python3 scripts/catalog_parity.py pokemon --before . --after "$review/unsigned"
  cp -R "$review/unsigned" "$work/site"
  # Refuses an empty pin and any reuse of the v1 production key.
  python3 scripts/publish_catalog.py pokemon keys "$work/public-keys.json"
  local key_id; key_id=$(python3 -c 'import json, sys; keys = json.load(open(sys.argv[1]))
assert len(keys) == 1, "pin exactly one Pokémon v2 key"; print(*keys)' "$work/public-keys.json")
  "$publisher" sign-v2 --expected-game pokemon --require-production-key true \
    --keys "$work/public-keys.json" --manifest "$review/unsigned/manifest.json" \
    --bundled-anchor "$anchor" --key-id "$key_id" \
    --private-key-file "$POKEMON_V2_PRODUCTION_KEY_RAW" --site-root "$work/site"
  python3 scripts/publish_catalog.py pokemon verify --site "$work/site" --expected-revision 1 \
    --publisher "$publisher"
  python3 scripts/r2_catalog_publish.py --site "$work/site" \
    --write-catalog-metadata "$work/catalog-publish-metadata.json" --namespace pokemon/v2 --revision 1
  python3 scripts/publish_catalog.py pokemon pack "$work/site" "$work/catalog-publish-metadata.json" \
    "$work/pokemon-v2-candidate.zip"
  summary+=("pokemon $work")
  shasum -a 256 "$work/site/pokemon/v2/current.json" "$work/pokemon-v2-candidate.zip"
}


sign_pokemon-revision-2() {
  sign_pokemon_successor 2
}

sign_pokemon-revision-3() {
  sign_pokemon_successor 3
}

sign_pokemon-revision-4() {
  sign_pokemon_successor 4
}

# Rebuild the reviewed candidate from the detached checkout and confirm that
# the published parent still matches the bundled seed and both live pointers.
sign_pokemon_successor() {
  local revision=$1
  local parent_revision=$((revision - 1))
  local review parent review_id candidate_manifest pointer parent_manifest
  case "$revision" in
    2)
      review=$handoff/pokemon-v2-revision-2-price-authority
      parent=$handoff/pokemon-v2-revision-1-preflight/production.jPIvxAI3
      review_id=pokemon-price-authority-v2-candidate
      candidate_manifest=91aac1f4e2aada98f897596ebf10c008efb31ded6757f5cd833967ebf505e6f1
      pointer=8e3f7cf7f2f2b4cf84297b4d236fdf5bd7ac0b7c0a765afd51211cbf7b7116eb
      parent_manifest=0845f4b1dd5c0e64f7c8863ebe15bcab57c5782b2408374504345828bfa50f92
      ;;
    3)
      # Corrective finish certification with the same 301 reviewed mappings as revision 2.
      review=$handoff/pokemon-v2-revision-3-corrective-review
      parent=$handoff/pokemon-v2-revision-2-price-authority/production.zjM7sVth
      review_id=pokemon-corrective-review-20261212
      candidate_manifest=c53ae5e9a295cf8cbe94fb70dc101718c44c1b7dd0dcdd6a77997e619a816ad1
      pointer=1abf5ca86dcd585ba5868455320883afa7de8e49f8a97f177eb96ffcfc7cdd32
      parent_manifest=7114d5fb9bbe3b3bd7aae112e964d0a33c331d7ff5f1d406ab43f96bcc8a8768
      ;;
    4)
      # Finish certification of 135 sets and 10 print-run sets (#247), with the same reviewed mappings.
      review=$handoff/pokemon-v2-revision-4-finish-certification
      parent=$handoff/pokemon-v2-revision-3-corrective-review/production.ldHB2vwR
      review_id=pokemon-finish-certification-20261218
      candidate_manifest=0b5fda4a2f027047ddf0ed90a627e63a803f4d4fd3e2e527e7d5b78dcb7e6a25
      pointer=fc5b8563b46a767acea241e43d9d28aa987f6d0fb195f9c3fe5b06cfcdd03c68
      parent_manifest=87be682d0887a4f364dad4c9ab14e45e48f584aa224351dbed28d6c2a3a88a95
      ;;
  esac
  mkdir -p "$review"
  local work; work=$(mktemp -d "$review/production.XXXXXXXX")
  python3 scripts/pokemon_catalog_v2.py candidate --output-dir "$work/unsigned" \
    --review-id "$review_id" --with-market-mappings
  printf '%s  %s\n' \
    "$candidate_manifest" "$work/unsigned/manifest.json" \
    "$pointer" "$parent/site/pokemon/v2/current.json" \
    "$parent_manifest" "$parent/site/pokemon/v2/manifests/$parent_manifest.json" | shasum -a 256 -c
  local anchor; anchor=$(python3 -c 'import sys; sys.path.insert(0, "scripts"); import publish_catalog as p
print(p.pokemon_anchors(False)[0][1])')
  test "$anchor" = "$parent_manifest"
  python3 scripts/catalog_parity.py pokemon --before . --after "$work/unsigned"
  python3 scripts/catalog_release_preflight.py --game pokemon-v2 --tree "$work/unsigned"
  for host in catalog.scan-stash.com catalog-staging.scan-stash.com; do
    curl -fsS "https://$host/pokemon/v2/current.json" -o "$work/$host-current.json"
    cmp "$work/$host-current.json" "$parent/site/pokemon/v2/current.json"
  done
  cp -R "$parent/site" "$work/site"
  cp -R "$work/unsigned/pokemon/v2/shards/." "$work/site/pokemon/v2/shards/"
  python3 scripts/publish_catalog.py pokemon keys "$work/public-keys.json"
  local key_id; key_id=$(python3 -c 'import json, sys; keys = json.load(open(sys.argv[1]))
assert len(keys) == 1, "pin exactly one Pokémon v2 key"; print(*keys)' "$work/public-keys.json")
  "$publisher" sign-v2 --expected-game pokemon --require-production-key true \
    --keys "$work/public-keys.json" --manifest "$work/unsigned/manifest.json" \
    --bundled-anchor "$anchor" --key-id "$key_id" \
    --private-key-file "$POKEMON_V2_PRODUCTION_KEY_RAW" --site-root "$work/site"
  cmp "$work/site/pokemon/v2/previous.json" "$parent/site/pokemon/v2/current.json"
  python3 scripts/publish_catalog.py pokemon verify --site "$work/site" --expected-revision "$revision" \
    --publisher "$publisher"
  python3 scripts/r2_catalog_publish.py --site "$work/site" \
    --write-catalog-metadata "$work/catalog-publish-metadata.json" --namespace pokemon/v2 \
    --revision "$revision" --previous-revision "$parent_revision" --previous-pointer "$work/site/pokemon/v2/previous.json"
  python3 scripts/publish_catalog.py pokemon pack "$work/site" "$work/catalog-publish-metadata.json" \
    "$work/pokemon-v2-candidate.zip"
  summary+=("pokemon-revision-$revision $work")
  shasum -a 256 "$work/site/pokemon/v2/current.json" "$work/pokemon-v2-candidate.zip"
}


# Yu-Gi-Oh! v2 revision 4: the compact price scope (N3, #195) in the `meta`
# shard. The unsigned candidate is regenerated from this `main` checkout's
# bundled revision 3 input and must match the reviewed bytes. Its parent is
# the published revision 3, which must still be live.
sign_yugioh-revision-4() {
  local review=$handoff/yugioh-revision-4-price-scope
  local parent=$handoff/yugioh-revision-3-draft/production.sQbnZMou
  local v1_seed=/Volumes/T7/CodexBuild/YuGiOh-v2-rev2-rehearsal/trusted-v1-seed.json
  mkdir -p "$review"
  local work; work=$(mktemp -d "$review/production.XXXXXXXX")
  local pointer=adc68c2c1069cb885d3f58cc1817c9c7acfb9592d337a031374e7448c62934a9
  local parent_manifest=3ab1ed66c984bda6052091a961caf4d66082c1b0f0cb9fbfc0c60fc5d0a44ffe
  printf '%s  %s\n' \
    cc42abecc9b2e14bb0714c4181dbcafc48d43bb90428a37b1d71ac8d99c48ab7 TradingCardScanner/YuGiOhCatalogSeed/catalog.json \
    "$parent_manifest" TradingCardScanner/YuGiOhCatalogSeed/hosted-manifest.json \
    5e57fcc0df7d9011c6c1934b7fbb2ef53313f4fcdd2324906cef9d43353dc5c4 "$v1_seed" \
    "$pointer" "$parent/site/yugioh/v2/current.json" \
    "$parent_manifest" "$parent/site/yugioh/v2/manifests/$parent_manifest.json" | shasum -a 256 -c
  python3 scripts/yugioh_catalog_v2.py build --input TradingCardScanner/YuGiOhCatalogSeed/catalog.json \
    --output-dir "$work/unsigned" --revision 4 --status approved --review-id yugioh-compact-price-scope-n3 \
    --with-price-scope --parent-manifest "$parent/site/yugioh/v2/manifests/$parent_manifest.json"
  printf '%s  %s\n' \
    641e1bd46944efb8c88c12f0370c7f140d251b701d3516437d9d98c5bf500b23 "$work/unsigned/manifest.json" | shasum -a 256 -c
  python3 scripts/catalog_parity.py yugioh --before TradingCardScanner/YuGiOhCatalogSeed/catalog.json \
    --after "$work/unsigned"
  # The live revision 3 must still be the predecessor on both hostnames.
  for host in catalog.scan-stash.com catalog-staging.scan-stash.com; do
    curl -fsS "https://$host/yugioh/v2/current.json" -o "$work/$host-current.json"
    cmp "$work/$host-current.json" "$parent/site/yugioh/v2/current.json"
  done
  cp -R "$parent/site" "$work/site"
  cp -R "$work/unsigned/yugioh/v2/shards/." "$work/site/yugioh/v2/shards/"
  python3 scripts/publish_catalog.py yugioh keys "$work/public-keys.json"
  "$publisher" sign-v2 --expected-game yugioh --require-production-key true \
    --keys "$work/public-keys.json" --manifest "$work/unsigned/manifest.json" \
    --bundle "$v1_seed" --bundled-anchor "$parent_manifest" \
    --key-id yugioh-production-2026-12-06-01 --private-key-file "$YGO_PRODUCTION_KEY_RAW" \
    --site-root "$work/site"
  cmp "$work/site/yugioh/v2/previous.json" "$parent/site/yugioh/v2/current.json"
  python3 scripts/publish_catalog.py yugioh verify --site "$work/site" --expected-revision 4 \
    --publisher "$publisher"
  python3 scripts/r2_catalog_publish.py --site "$work/site" \
    --write-catalog-metadata "$work/catalog-publish-metadata.json" --namespace yugioh/v2 \
    --revision 4 --previous-revision 3 --previous-pointer "$work/site/yugioh/v2/previous.json"
  python3 scripts/publish_catalog.py yugioh pack "$work/site" "$work/catalog-publish-metadata.json" \
    "$work/yugioh-v2-candidate.zip"
  summary+=("yugioh-revision-4 $work")
  shasum -a 256 "$work/site/yugioh/v2/current.json" "$work/yugioh-v2-candidate.zip"
}

for game in "$@"; do
  echo "== $game"
  "sign_$game"
done
echo
echo "Signed and packed. Nothing was uploaded or published."
printf '%s\n' "${summary[@]}"
