import gzip
import io
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from capture_magic_source import API, CaptureClient, bulk_metadata, capture, checked_url


class FakeClient(CaptureClient):
    payload = gzip.compress(b'{"object":"card"}\n', mtime=0)
    download_url = "https://data.scryfall.io/default.jsonl.gz"

    def __init__(self, *, changing=False, expected_bytes=None):
        self.changing = changing
        self.expected_bytes = expected_bytes if expected_bytes is not None else len(self.payload)
        self.metadata_reads = 0
        self.requests = []

    def api_json(self, url, route):
        self.requests.append(url)
        if route.startswith("/bulk-data/"):
            self.metadata_reads += 1
            day = 4 if self.changing and self.metadata_reads == 2 else 3
            return {"object": "bulk_data", "type": "default_cards", "updated_at": f"2026-12-0{day}T00:00:00Z",
                    "jsonl_download_uri": self.download_url, "compressed_size": self.expected_bytes}
        if route == "/sets":
            return {"object": "list", "has_more": False, "data": [{"object": "set", "code": "tst"}]}
        return {"object": "list", "has_more": "page=2" not in url,
                "next_page": API + "/migrations?page=2", "data": [{"object": "migration", "page": url}]}

    def request(self, url, *, accept, bulk=False, route=None):
        self.requests.append(url)
        return io.BytesIO(self.payload)


class CaptureMagicSourceTests(unittest.TestCase):
    def test_capture_follows_migrations_and_writes_a_verifiable_receipt(self):
        from build_magic_catalog import capture_receipt

        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "capture"
            client = FakeClient()
            capture(client, path)
            self.assertIn(API + "/migrations?page=2", client.requests)
            self.assertEqual(capture_receipt(path)["updated_at"], "2026-12-03T00:00:00Z")
            (path / "sets.json").write_text("{}")
            with self.assertRaisesRegex(ValueError, "digest mismatch"):
                capture_receipt(path)

    def test_does_not_leave_receipt_on_incomplete_or_changing_capture(self):
        for client, message in ((FakeClient(expected_bytes=1), "exceeds"),
                                (FakeClient(expected_bytes=999), "Incomplete"),
                                (FakeClient(changing=True), "changed during")):
            with self.subTest(message=message), tempfile.TemporaryDirectory() as folder:
                path = Path(folder) / "capture"
                with self.assertRaisesRegex(ValueError, message):
                    capture(client, path)
                self.assertEqual(list(Path(folder).iterdir()), [])

    def test_validates_bulk_origin_and_size_and_pagination_route(self):
        metadata = FakeClient().api_json(API + "/bulk-data/default-cards", "/bulk-data/default-cards")
        for url in ("http://data.scryfall.io/asset", "https://scryfall.io.example.org",
                    "https://user@data.scryfall.io/asset", "https://data.scryfall.io:8443/asset"):
            with self.subTest(url=url), self.assertRaises(ValueError):
                bulk_metadata({**metadata, "jsonl_download_uri": url})
        for size in (0, True, 1024**3 + 1):
            with self.subTest(size=size), self.assertRaises(ValueError):
                bulk_metadata({**metadata, "compressed_size": size})
        with self.assertRaises(ValueError):
            checked_url(API + "/sets", route="/migrations")
