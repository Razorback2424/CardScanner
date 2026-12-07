#!/usr/bin/env python3
"""The Python transition check agrees with the app on the shared fixture cases.

`YuGiOhIntegrationTests.testSharedTransitionFixtureCases` runs the same cases through `YuGiOhCatalog.validateTransition`.
"""

from __future__ import annotations

import copy
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import yugioh_catalog_v2 as ygo_v2  # noqa: E402

FIXTURE = Path(__file__).resolve().parents[2] / "TestFixtures/YuGiOhDelivery/transition-cases.json"


def apply_edits(base: dict, edits: list[dict]) -> dict:
    document = copy.deepcopy(base)
    for edit in edits:
        *parents, last = edit["path"]
        target = document
        for step in parents:
            target = target[step]
        if edit.get("remove"):
            del target[last]
        else:
            target[last] = edit["value"]
    return document


class YuGiOhTransitionFixtureTests(unittest.TestCase):
    def test_shared_cases(self) -> None:
        fixture = json.loads(FIXTURE.read_text())
        self.assertGreaterEqual(len(fixture["cases"]), 10)
        for case in fixture["cases"]:
            with self.subTest(case["name"]):
                new = apply_edits(fixture["base"], case["edits"])
                problems = ygo_v2.transition_problems(
                    fixture["base"], new, reviewed_same_snapshot=case["reviewedSameSnapshot"])
                self.assertEqual(problems == [], case["accepted"], problems)


if __name__ == "__main__":
    unittest.main()
