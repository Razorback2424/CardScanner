import gzip
import hashlib
import json
import os
from contextlib import redirect_stderr
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from build_magic_catalog import build_magic_v2, image_url, load_and_reassemble_magic_v2, migration_rows
from catalog_parity import compare, magic_pair
from catalog_sharding import canonical_bytes, encode_url, sha256_hex, write_sharded_tree
from magic_catalog_seed import pack, verify


DATE = "2026-12-03T00:00:00Z"


def uuid(i):
    return f"00000000-0000-4000-8000-{i:012d}"


def images(printing, face, stamp):
    return {size: image_url(printing, size, face, stamp) for size in ("small", "normal", "large", "art_crop")}


def capture(directory, sets, cards, migrations=()):
    directory.mkdir()
    files = {
        "sets.json": json.dumps({"object": "list", "has_more": False, "data": sets}).encode(),
        "migrations.json": json.dumps({"object": "list", "has_more": False, "data": list(migrations)}).encode(),
        "default-cards.jsonl.gz": gzip.compress("".join(json.dumps(card) + "\n" for card in cards).encode(), mtime=0),
    }
    for name, raw in files.items():
        (directory / name).write_bytes(raw)
    (directory / "receipt.json").write_text(json.dumps({
        "updated_at": DATE, "sha256": {name: hashlib.sha256(raw).hexdigest() for name, raw in files.items()}
    }))


class MagicV2BuilderTests(unittest.TestCase):
    def setUp(self):
        self.sets = [
            {"object": "set", "id": uuid(1), "code": "tst", "name": "Fixture Set", "set_type": "expansion",
             "digital": False, "released_at": "2005-01-01"},
            {"object": "set", "id": uuid(2), "code": "tst99", "name": "Fixture Tokens", "set_type": "token",
             "digital": False, "parent_set_code": "tst"},
            {"object": "set", "id": uuid(3), "code": "excl", "name": "Fixture Minigame", "set_type": "minigame",
             "digital": False},
            {"object": "set", "id": uuid(4), "code": "toff", "name": "Parentless Tokens", "set_type": "token",
             "digital": False},
            {"object": "set", "id": uuid(5), "code": "atst", "name": "Fixture Art Series", "set_type": "memorabilia",
             "digital": False, "parent_set_code": "tst"},
        ]
        self.descriptors = [
            {"scryfallSetID": row["id"], "code": row["code"].upper(), "displayName": row["name"],
             "setType": row["set_type"], "scanEnabled": False, "browseEnabled": index == 0,
             **({"releaseDate": row["released_at"]} if "released_at" in row else {}),
             **({"parentSetCode": "TST", "routingKind": {1: "token", 4: "artCard"}[index]} if index in (1, 4) else {})}
            for index, row in enumerate(self.sets)
        ]
        normal = {"object": "card", "id": uuid(110), "oracle_id": uuid(100), "name": "Fixture Card",
                  "lang": "en", "digital": False, "games": ["paper"], "set_id": uuid(1), "set": "tst",
                  "collector_number": "12★", "layout": "normal", "rarity": "rare", "frame": "2003",
                  "variation": False, "finishes": ["nonfoil", "foil"], "released_at": "2005-01-01",
                  "oversized": False, "image_uris": images(uuid(110), "front", "1800"), "tcgplayer_id": 123}
        variation = {**normal, "id": uuid(111), "variation": True, "variation_of": uuid(110),
                     "finishes": ["etched"], "tcgplayer_etched_id": 345, "image_uris": None}
        reversible = {**normal, "id": uuid(112), "oracle_id": None, "name": "Front // Back", "layout": "reversible_card",
                      "image_uris": None, "card_faces": [
                          {"name": "Front", "oracle_id": uuid(201), "artist": "Ana Rocha",
                           "image_uris": images(uuid(112), "front", "1800")},
                          {"name": "Back", "oracle_id": uuid(200), "artist": "José Silva",
                           "image_uris": images(uuid(112), "back", "1810")},
                      ]}
        self.cards = [
            normal, variation, reversible,
            {**normal, "id": uuid(113), "oracle_id": uuid(205), "name": "Token", "set": "tst99", "set_id": uuid(2),
             "layout": "token", "image_uris": None},
            {**normal, "id": uuid(114), "oracle_id": uuid(206), "name": "Minigame Card", "set": "excl", "set_id": uuid(3),
             "image_uris": None},
            {**normal, "id": uuid(115), "oracle_id": uuid(207), "name": "Parentless Token", "set": "toff", "set_id": uuid(4),
             "layout": "token", "image_uris": None},
            {**normal, "id": uuid(116), "oracle_id": uuid(208), "name": "Art Card", "set": "atst", "set_id": uuid(5),
             "layout": "art_series", "image_uris": None},
            {**normal, "lang": "fr"}, {**normal, "digital": True}, {**normal, "games": ["arena"]},
        ]
        self.families = {"tst/12★": {"oracleID": uuid(100), "members": [
            {"id": uuid(110), "setCode": "tst", "collectorNumber": "12★", "label": "Original"},
            {"id": uuid(111), "setCode": "tst", "collectorNumber": "12★", "label": "Etched variation"},
        ]}}

    def test_rebuild_carries_only_matching_approved_marketplace_binding(self):
        card = {**self.cards[0], "finishes": ["foil"], "illustration_id": uuid(999)}
        card.pop("tcgplayer_id")
        card_id = card["id"]
        binding = {"set": "tst", "number": "12★", "name": card["name"], "finish": "foil",
                   "illustrationID": uuid(999), "productID": 789}
        with tempfile.TemporaryDirectory() as folder, patch(
            "build_magic_catalog.approved_bindings", return_value={card_id: binding}
        ):
            root = Path(folder)
            for name, expected in (("matching", 789), ("changed", None)):
                source, target = root / name, root / f"{name}-tree"
                printing = card if expected else {**card, "illustration_id": uuid(998)}
                capture(source, self.sets, [printing])
                manifest, shards, _ = build_magic_v2(source, self.descriptors, {})
                write_sharded_tree(target, manifest=manifest, shard_bytes_by_path=shards, write_immutable_manifest=False)
                rebuilt = load_and_reassemble_magic_v2(target)["printings"][card_id]
                self.assertEqual(rebuilt.get("tcgplayer_id"), expected)
                self.assertEqual(rebuilt["finishes"], ["foil"])

    def test_deterministic_build_reassembles_and_has_source_parity(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            source, candidate = root / "source", root / "candidate"
            descriptor_path = root / "descriptors.json"
            capture(source, self.sets, self.cards)
            descriptors = self.descriptors
            if publisher := os.environ.get("MAGIC_CATALOG_PUBLISHER"):
                command = [publisher, "describe-paper-sets", "--input", str(source / "sets.json"),
                           "--generated-at", DATE]
                descriptors = json.loads(subprocess.check_output(command))
                self.assertEqual(sorted(descriptors, key=lambda row: row["code"]),
                                 sorted(self.descriptors, key=lambda row: row["code"]))
            descriptor_path.write_text(json.dumps(descriptors))
            manifest, shards, report = build_magic_v2(source, descriptors, self.families)
            self.assertEqual((manifest, shards, report), build_magic_v2(source, descriptors, self.families))
            write_sharded_tree(candidate, manifest=manifest, shard_bytes_by_path=shards, write_immutable_manifest=False)
            before, after = magic_pair(source, candidate, descriptor_path)
            self.assertEqual(compare(before, after), [])
            self.assertEqual(report["excluded"], {"digital": 1, "nonEnglish": 1, "nonPaper": 1})
            assembled = load_and_reassemble_magic_v2(candidate)
            self.assertEqual(assembled["sets"]["tst"]["tileArtwork"], [
                {"id": uuid(110), "face": "front", "stamp": "1800"},
                {"id": uuid(112), "face": "front", "stamp": "1800"},
            ])
            self.assertEqual(assembled["printings"][uuid(112)]["faceImageStamps"], ["1800", "1810"])
            self.assertEqual(assembled["printings"][uuid(112)]["illustratorCredits"], ["Ana Rocha", "José Silva"])
            self.assertEqual(assembled["sets"]["tst"]["illustrators"], ["Ana Rocha", "José Silva"])
            self.assertEqual(assembled["printings"][uuid(112)]["oracleKey"], f"{uuid(200)}:{uuid(201)}")
            self.assertEqual(assembled["families"], self.families)

    def test_a_set_dated_after_the_historical_cutoff_cannot_hold_an_earlier_printing(self):
        # Historical scans skip later-dated sets before opening them.
        for released, valid in (("2014-07-17", True), ("2014-07-18", False)):
            with self.subTest(released=released), tempfile.TemporaryDirectory() as folder:
                root = Path(folder)
                source, candidate = root / "source", root / "candidate"
                sets = [{**self.sets[0], "released_at": released}, *self.sets[1:]]
                descriptors = [{**self.descriptors[0], "releaseDate": released}, *self.descriptors[1:]]
                capture(source, sets, self.cards)
                manifest, shards, _ = build_magic_v2(source, descriptors, self.families)
                write_sharded_tree(candidate, manifest=manifest, shard_bytes_by_path=shards, write_immutable_manifest=False)
                if valid:
                    load_and_reassemble_magic_v2(candidate)
                else:
                    with self.assertRaisesRegex(ValueError, "historical cutoff"):
                        load_and_reassemble_magic_v2(candidate)

    def test_invalid_input_cannot_form_a_candidate(self):
        for changes, error in (({"object": "list"}, "Unexpected object"),
                               ({"set_id": uuid(5)}, "missing set descriptor"),
                               ({"image_uris": {**self.cards[0]["image_uris"], "large": "https://scryfall.com"}},
                                "image URLs"),
                               ({"finishes": ["plastic"]}, "Unknown or duplicate finish")):
            with self.subTest(changes=changes), tempfile.TemporaryDirectory() as folder:
                source = Path(folder) / "source"
                capture(source, self.sets, [{**self.cards[0], **changes}, *self.cards[1:]])
                with self.assertRaisesRegex(ValueError, error):
                    build_magic_v2(source, self.descriptors, self.families)

    def test_removal_without_migration_needs_a_reasoned_approval_once(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / "source"
            capture(source, self.sets, self.cards)
            published = {uuid(110): {}, uuid(150): {}}
            previous = {"printings": published, "migrations": {}, "unresolvedPublishedIDs": []}
            with self.assertRaisesRegex(ValueError, "vanished without a migration"):
                build_magic_v2(source, self.descriptors, self.families, previous=previous)
            with self.assertRaisesRegex(ValueError, "needs a reason"):
                build_magic_v2(source, self.descriptors, self.families, previous=previous,
                               approved_removals={uuid(150): " "})
            manifest, shards, report = build_magic_v2(
                source, self.descriptors, self.families, previous=previous,
                approved_removals={uuid(150): "Scryfall withdrew a duplicate scan"})
            self.assertEqual(report["approvedRemovals"], {uuid(150): "Scryfall withdrew a duplicate scan"})
            supplement = next(shards[entry["path"]] for entry in manifest["shards"]
                              if entry["id"] == "supplement:migrations")
            self.assertEqual(json.loads(supplement)["unresolvedPublishedIDs"], [uuid(150)])
            carried = {"printings": {uuid(110): {}}, "migrations": {}, "unresolvedPublishedIDs": [uuid(150)]}
            _, _, report = build_magic_v2(source, self.descriptors, self.families, previous=carried)
            self.assertEqual(report["removedWithoutMigration"], [uuid(150)])

    def test_migrations_follow_chains_and_retain_old_entries(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / "source"
            capture(source, self.sets, self.cards, [
                {"object": "migration", "old_scryfall_id": uuid(301), "new_scryfall_id": uuid(302),
                 "migration_strategy": "merge"},
                {"object": "migration", "old_scryfall_id": uuid(302), "new_scryfall_id": uuid(110),
                 "migration_strategy": "merge"},
                {"object": "migration", "old_scryfall_id": uuid(303), "migration_strategy": "delete"},
                {"object": "migration", "old_scryfall_id": uuid(999), "migration_strategy": "delete"},
            ])
            self.assertEqual(migration_rows(source, {uuid(300): {"strategy": "merge", "target": uuid(301)}},
                                            {uuid(303)}, {uuid(110)}), {
                uuid(300): {"strategy": "merge", "target": uuid(301)},
                uuid(301): {"strategy": "merge", "target": uuid(302)},
                uuid(302): {"strategy": "merge", "target": uuid(110)},
                uuid(303): {"strategy": "delete"},
            })

    def test_cli_writes_the_report_outside_the_published_tree(self):
        from build_magic_catalog import main
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            capture(root / "source", self.sets, self.cards)
            (root / "descriptors.json").write_text(json.dumps(self.descriptors))
            arguments = ["--source", str(root / "source"), "--descriptors", str(root / "descriptors.json"),
                         "--revision", "1"]
            self.assertEqual(main([*arguments, "--output", str(root / "out" / "tree"),
                                   "--report", str(root / "out" / "tree" / "report.json")]), 1)
            self.assertFalse((root / "out" / "tree").exists())
            self.assertEqual(main([*arguments, "--output", str(root / "out" / "tree"),
                                   "--report", str(root / "out" / "report.json")]), 0)
            self.assertTrue((root / "out" / "report.json").is_file())
            self.assertFalse((root / "out" / "tree" / "build-report.json").exists())
            load_and_reassemble_magic_v2(root / "out" / "tree")

    def test_cli_builds_a_contiguous_signed_ancestry_and_refuses_mismatched_parents(self):
        from build_magic_catalog import main

        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            source, previous, parent = root / "source", root / "previous", root / "parent.json"
            descriptors = root / "descriptors.json"
            capture(source, self.sets, self.cards)
            descriptors.write_bytes(canonical_bytes(self.descriptors))
            genesis, shards, _ = build_magic_v2(source, self.descriptors, self.families)
            approved = dict(genesis, status="approved", reviewID="fixture")
            write_sharded_tree(previous, manifest=approved, shard_bytes_by_path=shards,
                               write_immutable_manifest=False)

            def write_envelope(payload):
                raw = canonical_bytes({
                    "keyID": "magic-production-test-key",
                    "payload": encode_url(canonical_bytes(payload)),
                    "signature": encode_url(bytes(64)),
                })
                parent.write_bytes(raw)
                return sha256_hex(raw)

            def build(revision, tree, flags):
                return main(["--source", str(source), "--descriptors", str(descriptors),
                             "--revision", str(revision), "--output", str(tree),
                             "--report", str(root / "report.json"), *flags])

            parents = ["--parent-manifest", str(parent)]
            flags = ["--previous", str(previous), *parents]
            for revision, requested, payload, error in (
                (3, flags, approved, "immediately follow"),
                (2, flags, dict(approved, reviewID="other"), "does not match"),
                (2, flags, genesis, "Expected an approved Magic"),
                (2, [], approved, "require --parent-manifest"),
                (2, parents, approved, "requires --previous"),
                (1, flags, approved, "cannot have a parent"),
            ):
                with self.subTest(revision=revision, error=error), redirect_stderr(io.StringIO()) as stderr:
                    write_envelope(payload)
                    refused = root / "refused"
                    self.assertEqual(build(revision, refused, requested), 1)
                    self.assertIn(error, stderr.getvalue())
                    self.assertFalse(refused.exists())

            digest_1 = write_envelope(approved)
            second = root / "second"
            self.assertEqual(build(2, second, flags), 0)
            manifest_path = second / "manifest.json"
            revision_2 = json.loads(manifest_path.read_bytes())
            self.assertEqual(revision_2["status"], "bundled")
            self.assertEqual(revision_2["parentRevision"], 1)
            self.assertEqual(revision_2["parentManifestSHA256"], digest_1)
            self.assertEqual(revision_2["ancestors"], {"1": digest_1})

            approved_2 = dict(revision_2, status="approved", reviewID="fixture-2")
            manifest_path.write_bytes(canonical_bytes(approved_2))
            digest_2 = write_envelope(approved_2)
            third = root / "third"
            self.assertEqual(build(3, third, ["--previous", str(second), *parents]), 0)
            revision_3 = json.loads((third / "manifest.json").read_bytes())
            self.assertEqual(revision_3["parentRevision"], 2)
            self.assertEqual(revision_3["parentManifestSHA256"], digest_2)
            self.assertEqual(revision_3["ancestors"], {"1": digest_1, "2": digest_2})

    def test_the_build_ships_the_captures_own_families_and_the_replay_check_holds_it_to_them(self):
        from build_magic_catalog import capture_families, main
        script = Path(__file__).resolve().parents[1] / "build_magic_printing_families.py"
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            source = root / "source"
            capture(source, self.sets, self.cards)
            (root / "descriptors.json").write_text(json.dumps(self.descriptors))
            self.assertEqual(main(["--source", str(source), "--descriptors", str(root / "descriptors.json"),
                                   "--revision", "1", "--output", str(root / "built"),
                                   "--report", str(root / "report.json")]), 0)
            self.assertEqual(load_and_reassemble_magic_v2(root / "built")["families"], capture_families(source))
            # A tree built from other families fails the replay.
            manifest, shards, _ = build_magic_v2(source, self.descriptors, self.families)
            write_sharded_tree(root / "stale", manifest=manifest, shard_bytes_by_path=shards,
                               write_immutable_manifest=False)
            for tree, code in (("built", 0), ("stale", 1)):
                result = subprocess.run([sys.executable, str(script), "--bulk", str(source / "default-cards.jsonl.gz"),
                                         "--sets", str(source / "sets.json"), "--through", "2026-12-03",
                                         "--check", "--catalog", str(root / tree)], capture_output=True, text=True)
                self.assertEqual(result.returncode, code, (tree, result.stderr))

    def test_a_migrated_id_that_returns_as_a_printing_stops_the_build(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / "source"
            capture(source, self.sets, self.cards)
            with self.assertRaisesRegex(ValueError, "printings again"):
                migration_rows(source, {uuid(110): {"strategy": "delete"}}, set(), {uuid(110)})

    def test_retained_native_fixture_matches_python_and_verifies_packed_shards(self):
        repo = Path(__file__).resolve().parents[2]
        fixture = json.loads((repo / "TestFixtures/TradingCards/MagicDelivery/printing-baseline.json").read_bytes())
        descriptors = [{k: v for k, v in row.items() if k != "tileArtwork"}
                       for row in json.loads(fixture["shards"]["meta"])["sets"]]
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            source, candidate, seed = (root / name for name in ("source", "candidate", "seed"))
            capture(source, fixture["sets"], fixture["cards"])
            receipt = source / "receipt.json"
            receipt.write_text(json.dumps({**json.loads(receipt.read_bytes()), "updated_at": fixture["capturedAt"]}))
            manifest, shards, _ = build_magic_v2(source, descriptors, fixture["families"])
            for entry in manifest["shards"]:
                if entry["id"] != "meta":
                    self.assertEqual(shards[entry["path"]], fixture["shards"][entry["id"]].encode())
            write_sharded_tree(candidate, manifest=manifest, shard_bytes_by_path=shards, write_immutable_manifest=False)
            pack(candidate, seed, allow_unsigned=True)
            verify(seed, root, allow_unsigned=True)
            with self.assertRaisesRegex(ValueError, "requires a signed manifest"):
                verify(seed, root, allow_unsigned=False)
            shard = next(seed.rglob("*.deflate"))
            shard.write_bytes(shard.read_bytes() + b"\x00")
            with self.assertRaisesRegex(ValueError, "Invalid Magic raw DEFLATE"):
                verify(seed, root, allow_unsigned=True)
