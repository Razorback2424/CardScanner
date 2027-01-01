"""Exact, owner-approved Magic marketplace bindings for the catalog builders."""

import json
from pathlib import Path


POLICY = Path(__file__).with_name("magic_20270101_approved_bindings.json")


def approved_bindings():
    return json.loads(POLICY.read_bytes())["entries"]


def matches_printing(printing, binding):
    return (
        printing["set"] == binding["set"]
        and printing["collector_number"] == binding["number"]
        and printing["name"] == binding["name"]
        and set(printing["finishes"]) == {binding["finish"]}
        and printing.get("illustration_id") == binding["illustrationID"]
        and printing.get("tcgplayer_etched_id") in (None, binding.get("supersededProductID"))
        and printing.get("tcgplayer_id") in (None, binding["productID"], binding.get("supersededProductID"))
    )


def matches_product(product, binding):
    return (
        product is not None
        and product.get("productId") == binding["productID"]
        and product.get("groupId") == binding["groupID"]
        and product.get("name") == binding["vendorTitle"]
        and [field["value"].strip() for field in product.get("extendedData", [])
             if field["name"] == "Number"] == binding["vendorNumbers"]
    )
