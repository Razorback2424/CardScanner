#!/usr/bin/env python3
"""A published Yu-Gi-Oh! printing keeps its card when upstream passcodes change."""

from __future__ import annotations

import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import build_yugioh_catalog as builder  # noqa: E402

P1 = "00000000-0000-4000-8000-000000000001"
P2 = "00000000-0000-4000-8000-000000000002"
OLD = "aaaaaaaa-0000-4000-8000-000000000000"
NEW = "bbbbbbbb-0000-4000-8000-000000000000"


def card(identifier, name, passcode=None):
    return {"id": identifier, "n": name, "pc": [passcode] if passcode else [], "sourceID": passcode,
            "imageIDs": [passcode] if passcode else []}


class KeepPublishedCardsTests(unittest.TestCase):
    def previous(self, name="Odd-Eyes"):
        return {"cards": [card(OLD, name)], "printings": [{"id": P1, "k": 0}]}

    def seed(self, *printings, name="Odd-Eyes"):
        return {"generation": "g", "cards": [card(NEW, name, 75787708)],
                "printings": [{"id": pid, "k": 0} for pid in printings]}

    def test_a_card_that_gains_its_passcode_keeps_its_published_uuid_with_the_new_evidence(self):
        seed = self.seed(P1)
        self.assertEqual(builder.keep_published_cards(seed, self.previous()), [P1])
        self.assertEqual(seed["cards"], [{"id": OLD, "n": "Odd-Eyes", "pc": [75787708], "sourceID": 75787708,
                                          "imageIDs": [75787708]}])
        self.assertEqual(seed["printings"], [{"id": P1, "k": 0}])
        self.assertNotEqual(seed["generation"], "g")

    def test_a_new_printing_stays_on_the_new_card_and_the_published_record_is_unchanged(self):
        seed = self.seed(P1, P2)
        builder.keep_published_cards(seed, self.previous())
        cards = {entry["id"]: entry for entry in seed["cards"]}
        self.assertEqual(cards[OLD], card(OLD, "Odd-Eyes"))
        self.assertEqual(cards[seed["cards"][seed["printings"][1]["k"]]["id"]]["id"], NEW)
        self.assertEqual(seed["cards"][seed["printings"][0]["k"]]["id"], OLD)

    def test_a_different_name_never_copies_evidence(self):
        seed = self.seed(P1, name="Odd-Eyes Pendulum")
        builder.keep_published_cards(seed, self.previous())
        self.assertEqual(seed["cards"], [card(OLD, "Odd-Eyes")])

    def test_nothing_changes_without_a_parent_or_a_move(self):
        seed = self.seed(P1)
        self.assertEqual(builder.keep_published_cards(seed, None), [])
        unchanged = {"cards": [card(NEW, "Odd-Eyes")], "printings": [{"id": P1, "k": 0}]}
        self.assertEqual(builder.keep_published_cards(seed, unchanged), [])
        self.assertEqual(seed["generation"], "g")


if __name__ == "__main__":
    unittest.main()


class KeepPublishedPricesTests(unittest.TestCase):
    """Decision O6: no new bundled TCGCSV price snapshot ships."""

    def observation(self, quote, stamp, kind="providerMarket", edition="yugiohUnlimited"):
        return {"e": edition, "t": kind, "q": quote, "h": stamp * 4, "s": stamp, "st": "providerSnapshot"}

    def test_published_quotes_stay_as_published_and_new_quotes_are_withheld(self):
        previous = {"cards": [], "printings": [{"id": P1, "m": [self.observation(5.0, "a")]}]}
        seed = {"generation": "g", "cards": [], "printings": [
            {"id": P1, "m": [self.observation(9.0, "b"),
                             self.observation(3.0, "b", edition="yugiohFirstEdition"),
                             self.observation(None, "b", kind="independentlyReviewed")]},
            {"id": P2, "m": [self.observation(4.0, "b")]}]}
        self.assertEqual(builder.keep_published_prices(seed, previous), 3)
        first, second = seed["printings"]
        self.assertEqual(first["m"][0], self.observation(5.0, "a"))
        self.assertIsNone(first["m"][1]["q"])
        self.assertEqual(first["m"][1]["h"], "bbbb", "membership evidence is kept")
        self.assertEqual(first["m"][2], self.observation(None, "b", kind="independentlyReviewed"))
        self.assertIsNone(second["m"][0]["q"])
        self.assertNotEqual(seed["generation"], "g")

    def test_nothing_changes_without_a_parent_or_a_difference(self):
        seed = {"generation": "g", "cards": [], "printings": [{"id": P1, "m": [self.observation(5.0, "a")]}]}
        self.assertEqual(builder.keep_published_prices(seed, None), 0)
        self.assertEqual(builder.keep_published_prices(seed, json.loads(json.dumps(seed))), 0)
        self.assertEqual(seed["generation"], "g")

    def test_listing_refresh_keeps_published_market_quote_and_snapshot(self):
        quote = self.observation(5.0, "a")
        previous = {"printings": [{"id": P1, "m": [quote]}]}
        listing = self.observation(None, "b", kind="providerListing")
        seed = {"generation": "g", "printings": [{"id": P1, "m": [listing]}]}

        self.assertEqual(builder.keep_published_prices(seed, previous), 1)
        self.assertEqual(seed["printings"][0]["m"], [quote])

    def test_missing_market_observation_is_restored_only_for_an_admitted_edition(self):
        quote = self.observation(5.0, "a")
        previous = {"printings": [{"id": P1, "m": [quote]}, {"id": P2, "m": [quote]}]}
        admitted = {"id": P1, "e": [quote["e"]], "m": []}
        unadmitted = {"id": P2, "e": [], "m": []}
        seed = {"generation": "g", "printings": [admitted, unadmitted]}

        self.assertEqual(builder.keep_published_prices(seed, previous), 1)
        self.assertEqual(admitted["m"], [quote])
        self.assertEqual(unadmitted["m"], [])

    def test_independently_reviewed_lane_retains_its_evidence(self):
        previous = {"printings": [{"id": P1, "m": [self.observation(5.0, "a")]}]}
        reviewed = self.observation(None, "b", kind="independentlyReviewed")
        seed = {"generation": "g", "printings": [{"id": P1, "m": [reviewed]}]}

        self.assertEqual(builder.keep_published_prices(seed, previous), 0)
        self.assertEqual(seed["printings"][0]["m"], [reviewed])

    def test_complete_published_quote_set_survives_listing_only_and_missing_slots(self):
        first = "yugioh1stEdition"
        limited = "yugiohLimited"
        old = {"printings": [{
            "id": P1,
            "m": [self.observation(5.0, "a"), self.observation(6.0, "b", edition=first),
                  self.observation(7.0, "c", edition=limited)],
        }], "referencePrintings": [{
            "id": P2, "m": [self.observation(8.0, "d")],
        }]}
        reviewed = self.observation(None, "e", kind="independentlyReviewed", edition=limited)
        current = {"generation": "new", "printings": [{
            "id": P1, "e": ["yugiohUnlimited", first, limited],
            "m": [self.observation(None, "f", kind="providerListing"), reviewed],
        }], "referencePrintings": [{
            "id": P2, "e": ["yugiohUnlimited", first],
            "m": [self.observation(9.0, "g"), self.observation(10.0, "h", edition=first)],
        }]}

        def quotes(catalog):
            return {(row["id"], quote["e"]): quote for row in builder.all_printings(catalog)
                    for quote in row["m"] if quote["q"] is not None}

        expected = quotes(old)
        del expected[P1, limited]  # The independently reviewed edition takes the sole observation slot.
        builder.keep_published_prices(current, old)

        self.assertEqual(quotes(current), expected)
        self.assertIn(reviewed, current["printings"][0]["m"])
