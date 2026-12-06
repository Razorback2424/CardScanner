import base64
from contextlib import redirect_stderr, redirect_stdout
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from urllib.parse import urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from catalog_sharding import build_manifest_payload, build_pointer_payload, canonical_bytes, sha256_hex
from magic_v2_release import approved_pointer, approve, fetch_release, main, site_from_seed, write_keys


ROOT = Path(__file__).resolve().parents[2]
SEED = ROOT / "TradingCardScanner/MagicCatalogV2Seed"
GENESIS = ROOT / "magic-publisher/v2-genesis-pointer.json"
ORIGIN = "https://catalog.example"
POINTER = "magic/v2/current.json"
DATE = "2026-12-05T00:00:00Z"


def envelope(payload):
    def encode(raw):
        return base64.urlsafe_b64encode(raw).decode().rstrip("=")

    return canonical_bytes({
        "keyID": "magic-production-test-key",
        "payload": encode(canonical_bytes(payload)),
        "signature": encode(bytes(64)),
    })


class MagicV2ReleaseTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.output = self.root / "output"
        shard = b'{"fixture":true}'
        digest = sha256_hex(shard)
        self.shard = f"magic/v2/shards/{digest}.json"
        self.manifest = build_manifest_payload(
            game="magic", revision=1, generation="magic-v2-1", status="approved",
            policy_version="magic-catalog-1", review_id="review-1", captured_at=DATE,
            summary={"setCount": 1},
            shard_entries=[{"id": "meta", "kind": "metadata", "path": self.shard,
                            "sha256": digest, "bytes": len(shard)}],
        )
        self.signed = envelope(self.manifest)
        self.pointer = build_pointer_payload(
            manifest=self.manifest, manifest_envelope_bytes=self.signed, published_at=DATE,
        )
        self.remote = {
            POINTER: envelope(self.pointer),
            self.pointer["manifestPath"]: self.signed,
            self.shard: shard,
        }
        self.requests = []

    def fetch(self, url, limit):
        request = urlsplit(url)
        self.assertEqual(request.scheme, "https")
        self.assertEqual(request.netloc, "catalog.example")
        self.requests.append((request.path, request.query, limit))
        body = self.remote.get(request.path.lstrip("/"))
        return (404, b"") if body is None else (200, body)

    def test_fetch_preserves_signed_tree_and_writes_canonical_unsigned_view(self):
        self.assertEqual(fetch_release(ORIGIN, self.output, self.fetch), 1)
        self.assertEqual((self.output / "manifest.json").read_bytes(), canonical_bytes(self.manifest))
        for name, raw in self.remote.items():
            self.assertEqual((self.output / name).read_bytes(), raw)
        self.assertRegex(self.requests[0][1], r"^r2v=[0-9a-f]+$")
        self.assertEqual(self.requests[1][1], "")
        self.assertEqual(self.requests[2][2], len(self.remote[self.shard]))

    def test_only_pointer_404_reports_absence(self):
        del self.remote[POINTER]
        with redirect_stdout(io.StringIO()) as stdout:
            code = main(["fetch", "--origin", ORIGIN, "--output", str(self.output)], fetch=self.fetch)
        self.assertEqual(code, 3)
        self.assertEqual(stdout.getvalue(), "absent\n")
        self.assertFalse(self.output.exists())
        self.remote[POINTER] = envelope(self.pointer)
        del self.remote[self.shard]
        with redirect_stderr(io.StringIO()) as stderr:
            code = main(["fetch", "--origin", ORIGIN, "--output", str(self.output)], fetch=self.fetch)
        self.assertEqual(code, 1)
        self.assertIn("Magic v2 release: HTTP 404", stderr.getvalue())
        self.assertFalse(self.output.exists())

    def test_corrupt_shard_leaves_no_partial_output(self):
        self.remote[self.shard] = self.remote[self.shard].replace(b"true", b"null")
        with self.assertRaisesRegex(ValueError, "Corrupt shard"):
            fetch_release(ORIGIN, self.output, self.fetch)
        self.assertFalse(self.output.exists())

    def test_wrong_manifest_size_and_path_are_rejected(self):
        for changes, message in (
            ({"manifestBytes": len(self.signed) + 1}, "Manifest byte count"),
            ({"manifestPath": "../manifest.json"}, "manifestPath"),
        ):
            with self.subTest(changes=changes):
                self.remote[POINTER] = envelope({**self.pointer, **changes})
                with self.assertRaisesRegex(ValueError, message):
                    fetch_release(ORIGIN, self.output, self.fetch)
                self.assertFalse(self.output.exists())

    def test_rejects_existing_output_and_non_https_origin_without_fetching(self):
        self.output.mkdir()
        with self.assertRaisesRegex(ValueError, "already exists"):
            fetch_release(ORIGIN, self.output, self.fetch)
        with self.assertRaisesRegex(ValueError, "HTTPS"):
            fetch_release("http://catalog.example", self.root / "unused", self.fetch)
        self.assertEqual(self.requests, [])

    def test_genesis_reconstructs_original_signed_artifacts(self):
        site_from_seed(SEED, GENESIS, self.output)
        raw = GENESIS.read_bytes()
        pointer = approved_pointer(raw)
        self.assertEqual((self.output / POINTER).read_bytes(), raw)
        self.assertEqual((self.output / pointer["manifestPath"]).read_bytes(), (SEED / "manifest.json").read_bytes())
        self.assertEqual(pointer["manifestSHA256"], sha256_hex((SEED / "manifest.json").read_bytes()))
        self.assertEqual(len(list(self.output.rglob("*.json"))), len(list(SEED.rglob("*.deflate"))) + 2)

    def test_genesis_refuses_a_pointer_for_a_different_manifest(self):
        pointer = approved_pointer(GENESIS.read_bytes())
        digest = pointer["manifestSHA256"]
        wrong = ("1" if digest[0] == "0" else "0") + digest[1:]
        pointer.update(manifestSHA256=wrong, manifestPath=f"magic/v2/manifests/{wrong}.json")
        path = self.root / "wrong-pointer.json"
        path.write_bytes(envelope(pointer))
        with self.assertRaisesRegex(ValueError, "Manifest SHA-256 mismatch"):
            site_from_seed(SEED, path, self.output)
        self.assertFalse(self.output.exists())

    def test_approve_only_transitions_the_requested_unsigned_candidate(self):
        candidate = dict(self.manifest, status="bundled")
        del candidate["reviewID"]
        path = self.root / "manifest.json"
        path.write_bytes(canonical_bytes(candidate))
        for review, revision in (("bad id", 1), ("approved-1", 2)):
            with self.assertRaises(ValueError):
                approve(self.root, review, revision)
            self.assertEqual(path.read_bytes(), canonical_bytes(candidate))
        approve(self.root, "approved-1", 1)
        self.assertEqual(path.read_bytes(), canonical_bytes(dict(self.manifest, reviewID="approved-1")))
        for invalid in (canonical_bytes(self.manifest), self.signed):
            path.write_bytes(invalid)
            with self.assertRaisesRegex(ValueError, "Expected unsigned bundled Magic"):
                approve(self.root, "approved-1", 1)
            self.assertEqual(path.read_bytes(), invalid)

    def test_keys_convert_the_production_public_pin(self):
        output = self.root / "keys.json"
        write_keys(ROOT / "Config/MagicCatalogProduction.xcconfig", output)
        keys = json.loads(output.read_bytes())
        self.assertEqual(list(keys), ["magic-production-2026-12-05-01"])
        self.assertEqual(len(base64.b64decode(next(iter(keys.values())), validate=True)), 32)
