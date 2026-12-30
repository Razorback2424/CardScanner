import unittest

from prepare_yugioh_research_successor import reviewed_family, same_family, validated_reasons


class YuGiOhResearchSuccessorTests(unittest.TestCase):
    def setUp(self):
        self.code = "LART-EN001"
        self.products = {158233: (2196, "The Lost Art Promotion", "Monster Reborn (LART-EN001)",
                                  "Ultra Rare", "Ultra Rare")}
        self.records = [{
            "printed": "Ultra Rare",
            "product": {"id": 158233, "title": "Monster Reborn (LART-EN001)"},
            "name": "Monster Reborn",
            "confidence": "high",
            "sources": ["Retained Lost Art checklist"],
            "ygoprodeckRowNote": "Yugipedia lists every LART code as Ultra Rare only.",
        }]
        self.source = {(83764719, "The Lost Art Promotion (series)", "Common"),
                       (83764719, "The Lost Art Promotion A", "Ultra Rare")}
        self.names = {83764719: "monster reborn"}

    def test_exact_checklist_repairs_only_the_known_lost_art_source_error(self):
        proof, blocker = reviewed_family(self.code, self.records, self.products)
        self.assertIsNone(blocker)
        reasons, blocker = validated_reasons(self.code, self.records, proof, self.products,
                                             self.source, self.names, {self.code: "monster reborn"})
        self.assertIsNone(blocker)
        self.assertIn("printingShortfall", reasons)
        self.assertIn("printingCorrespondenceGap", reasons)
        reasons, _ = validated_reasons(self.code, self.records, proof, self.products,
                                       self.source, self.names, {self.code: "different card"})
        self.assertNotIn("printingCorrespondenceGap", reasons)
        self.assertNotIn("rarityShortfall", reasons)

    def test_review_requires_exact_family_and_keeps_storage_conflicts_held(self):
        extra = {**self.products, 2: (2196, "The Lost Art Promotion", "Different Art", "Ultra Rare", "Ultra Rare")}
        self.assertIsNone(reviewed_family(self.code, self.records, extra)[0])
        printing = {"p": 158233, "g": 2196, "pn": "Monster Reborn (LART-EN001)", "r": "Ultra Rare", "ir": None}
        self.assertTrue(same_family([printing], self.products))
        self.assertFalse(same_family([dict(printing, ir="indistinguishableProduct")], self.products))
        self.assertFalse(same_family([dict(printing, r="Common")], self.products))


if __name__ == "__main__":
    unittest.main()
