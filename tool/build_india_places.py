"""Build the bundled India place index from the GeoNames India country export.

Usage: python tool/build_india_places.py IN.zip
Source: https://download.geonames.org/export/dump/IN.zip (GeoNames, CC BY 4.0).
Coordinates and names come from the same record. No population threshold.
"""
import argparse
import collections
import gzip
import hashlib
import json
from pathlib import Path
import re
import unicodedata
import zipfile

OUT = Path(__file__).resolve().parents[1] / "supabase/functions/location-search/india"
RETIRED = {"PPLH", "PPLQ", "PPLW"}
PREFIXES = ("State of ", "Union Territory of ", "National Capital Territory of ")


def key(text):
    # Fold Latin accents only. Vowel signs and dots distinguish Indic names.
    text = "".join(c for c in unicodedata.normalize("NFD", text.lower())
                   if not "\u0300" <= c <= "\u036f")
    return " ".join("".join(c if unicodedata.category(c)[0] in "LMN" else " "
                            for c in unicodedata.normalize("NFC", text)).split())


def shard(term):
    if re.match("[a-z]", term):
        return term[0] + str(ord(term[1:2] or " ") % 8)
    return "other"


def build(source):
    states, districts, subdistricts = {}, {}, {}
    def records():
        with zipfile.ZipFile(source) as archive, archive.open("IN.txt") as rows:
            for line in rows:
                yield line.decode("utf-8").rstrip("\r\n").split("\t")

    for row in records():
        state, district, sub = row[10:13]
        name = row[2] or row[1]
        if row[7] == "ADM1":
            for prefix in PREFIXES:
                name = name.removeprefix(prefix)
            states[state] = name
        elif row[7] == "ADM2":
            districts[state, district] = name
        elif row[7] == "ADM3":
            subdistricts[state, district, sub] = name

    if len(states) != 36:
        raise ValueError(f"Expected 36 states and union territories, got {states}")
    shards = collections.defaultdict(list)
    counts = collections.Counter()
    # Group homonyms before indexing so selection can keep separate city IDs.
    groups = collections.defaultdict(list)
    for row in records():
        if row[8] != "IN" or row[6] != "P" or row[7] in RETIRED:
            continue
        state, district, sub = row[10:13]
        # 04 is the old single D&N Haveli territory, merged in 2020.
        state = "52" if state == "04" else state
        place = row[2] or row[1]
        if state not in states or not 2 <= len(place) <= 100:
            continue
        lat, lon = map(float, row[4:6])
        if not (6 <= lat <= 38 and 68 <= lon <= 98):
            continue
        district_name = districts.get((state, district), "")
        sub_name = subdistricts.get((state, district, sub), "")
        aliases = {key(n) for n in [place, row[1], *row[3].split(",")] if n}
        aliases = sorted(a for a in aliases if 2 <= len(a) <= 80)
        if aliases:
            groups[state, key(place), district_name].append(
                (int(row[0]), place, sub_name, row[4], row[5], int(row[14] or 0), aliases))
    for (state, _, district), places in groups.items():
        sub_counts = collections.Counter(p[2] for p in places)
        for place_id, name, sub, lat, lon, population, aliases in places:
            detail = district
            if len(places) > 1:
                detail = ", ".join(x for x in [sub, district] if x)
                if not sub or sub_counts[sub] > 1:
                    detail = f"{detail} · {lat}, {lon}".strip(" ·")
            keys_by_shard = collections.defaultdict(list)
            for alias in aliases:
                keys_by_shard[shard(alias)].append(alias)
            for bucket, keys in keys_by_shard.items():
                shards[bucket].append([keys, place_id, name, state, detail, float(lat), float(lon), population])
            counts[state] += 1
    if set(counts) != set(states) or sum(counts.values()) < 500_000:
        raise ValueError(f"Incomplete source: {counts}")
    OUT.mkdir(parents=True, exist_ok=True)
    digests = {}
    for bucket, rows in sorted(shards.items()):
        rows.sort(key=lambda r: r[1])
        data = json.dumps(rows, separators=(",", ":"), ensure_ascii=False).encode()
        compressed = gzip.compress(data, compresslevel=9, mtime=0)
        (OUT / (bucket + ".gz")).write_bytes(compressed)
        digests[bucket] = hashlib.sha256(compressed).hexdigest()
    manifest = {"source": "GeoNames", "license": "CC BY 4.0",
                "url": "https://www.geonames.org/", "source_sha256": hashlib.sha256(source.read_bytes()).hexdigest(),
                "states": dict(sorted(states.items())), "counts": dict(sorted(counts.items())),
                "shards": digests}
    (OUT / "index.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"{sum(counts.values()):,} places across {len(states)} states/UTs, {len(shards)} shards")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    build(parser.parse_args().source)
