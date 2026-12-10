"""Build migration 356 from the same Census and SBM sources as the India picker.

Usage: python tool/build_municipal_matching_areas.py PC11_TV_DIR.xlsx SBM_ULBs.geojsonl IN.zip
Pass LGD_Villages.geojsonl as the fourth argument to generate supplement 357.
Shapely 2 is required only at build time. Coordinates in a boundary's
uncertain outer strip keep their original city identity.
"""
import hashlib
import json
from pathlib import Path
import re
import sys
from collections import defaultdict
from zipfile import ZipFile

import shapely
from shapely.geometry import shape

from build_india_places import OUT, key
from package_india_places import official_towns


def sql_string(value):
    return "'" + value.replace("'", "''") + "'"


def directory_names(geonames, areas):
    # A modern name needs two independent links: this city's own alternate
    # name matches the official name, and its point lies inside the boundary.
    tree = shapely.STRtree([area[2] for area in areas])
    official = [{key(n) for n in names} for _, names, _ in areas]
    additions = defaultdict(set)
    with ZipFile(geonames) as archive, archive.open("IN.txt") as source:
        for line in source:
            row = line.decode("utf-8").rstrip("\r\n").split("\t")
            if row[6] != "P" or row[8] != "IN":
                continue
            if not (row[7] == "PPLC" or row[7].startswith("PPLA") or
                    (row[7] == "PPL" and int(row[14] or 0) >= 5000)):
                continue
            names = {key(n) for n in [row[1], row[2], *row[3].split(",")] if n}
            point = shapely.Point(float(row[5]), float(row[4]))
            codes = {areas[i][0] for i in tree.query(point, predicate="within") if names & official[i]}
            if len(codes) == 1:
                additions[codes.pop()].update(n.strip().lower() for n in row[1:3] if n.strip())
    return additions


def same_census_state(old, current):
    return old == current or (old, current) in {
        ("28", "36"), ("28", "37"), ("01", "38"), ("25", "26")
    }


def build(census, urban, geonames, lgd=None):
    manifest = json.loads((OUT / "index.json").read_text("utf-8"))
    inputs = [
        (census, manifest["census_town_aliases_source_sha256"]),
        (urban, manifest["inputs"]["SBM_ULBs.geojsonl"]),
        (geonames, manifest["source_sha256"]),
    ]
    if lgd:
        inputs.append((lgd, manifest["inputs"]["LGD_Villages.geojsonl"]))
    for source, digest in inputs:
        with source.open("rb") as stream:
            if hashlib.file_digest(stream, "sha256").hexdigest() != digest:
                raise ValueError(f"Source differs from the approved directory: {source.name}")
    towns = official_towns(census)
    areas = []
    # Census and SBM identify the municipality. A ward/village label on one
    # piece of a multipart LGD geometry is not an alias for the whole city.
    urban_names = defaultdict(set)
    if lgd:
        with urban.open(encoding="utf-8-sig") as source:
            for line in source:
                props = json.loads(line)["properties"]
                code = str(props.get("ulbcode") or "")
                raw = (props.get("ulbnm") or "").strip().lower()
                state = str(props.get("stcode") or "").zfill(2)
                if code in towns and raw and same_census_state(towns[code][0], state):
                    urban_names[code].add(raw)
        # The corporations of Greater Mumbai and Greater Hyderabad include
        # the cities with those names. Navi Mumbai and Hyderabad village do
        # not acquire these identities outside the respective polygons.
        urban_names["802794"].add("mumbai")
        urban_names["802918"].add("hyderabad")
    with (lgd or urban).open(encoding="utf-8-sig") as stream:
        for line in stream:
            feature = json.loads(line)
            props = feature["properties"]
            code = str(props.get("vilcode11" if lgd else "ulbcode") or "").strip()
            if code not in towns or not code.isdigit() or not feature.get("geometry"):
                continue
            census_state, town_name = towns[code]
            state = str(props.get("stcode11" if lgd else "stcode") or "").strip().zfill(2)
            if (lgd or state != "00") and not same_census_state(census_state, state):
                continue
            boundary = shape(feature["geometry"])
            if not boundary.is_valid:
                boundary = boundary.buffer(0)
            # Simplify only an inward buffer and verify containment. Simplifying
            # the raw boundary could incorrectly admit an adjoining settlement.
            core = shapely.set_precision(boundary.buffer(-0.0006).simplify(0.0003), 0.00001)
            if core.is_empty or core.geom_type not in {"Polygon", "MultiPolygon"} or not boundary.covers(core):
                continue
            if lgd:
                names = {town_name.split(" (")[0].strip().lower(), *urban_names[code]} - {""}
            else:
                source_name = re.sub(r"\s*\((?:NDMC|MCC?|NP|NPP|TMC|CMC|CB|MB|TP|NAC|CT)\)\s*$",
                                     "", props.get("ulbnm") or "", flags=re.I)
                names = {s.strip().lower() for s in (town_name, source_name) if s.strip()}
            if names:
                areas.append((int(code), names, core))
    additions = directory_names(geonames, areas)
    records = []
    for code, names, core in areas:
        all_names = sorted(set(names) | additions[code])
        geometry = shapely.to_wkt(core, rounding_precision=5)
        records.append(f"({code}, ARRAY[{','.join(map(sql_string, all_names))}], "
                       f"public.ST_GeomFromText({sql_string(geometry)},4326))")
    if len(records) < 2500:
        raise ValueError("Incomplete municipal boundary extract")
    target = Path(__file__).resolve().parents[1] / "supabase/migrations/356_india_municipal_areas.sql"
    header = ("-- Generated by tool/build_municipal_matching_areas.py from Census 2011, SBM Urban and GeoNames.\n"
              "-- Sources and licensing: supabase/functions/location-search/india/NOTICE.md.\n"
              "-- Interior polygons serve identity checks only. A municipality can have multiple parts.\n")
    if lgd:
        target = target.with_name("357_lgd_municipal_areas.sql")
        header = ("-- LGD municipal interiors linked by Census town code. Generated by tool/build_municipal_matching_areas.py.\n"
                  "-- Sources and licensing: supabase/functions/location-search/india/NOTICE.md.\n")
    with target.open("w", encoding="utf-8", newline="\n") as output:
        output.write(header)
        for i in range(0, len(records), 60):
            output.write("INSERT INTO private.india_municipal_areas (town_code, names, boundary) VALUES\n")
            output.write(",\n".join(records[i:i+60]) + ";\n")
        output.write("ANALYZE private.india_municipal_areas;\n")
        output.write("-- Run the matching trigger for existing cities as well as future selections.\n")
        output.write("-- Finish concurrent selections before taking the backfill snapshot.\n")
        output.write("DO $backfill$\nBEGIN\n"
                     "  LOCK TABLE public.cities IN SHARE ROW EXCLUSIVE MODE;\n"
                     "  UPDATE public.cities c SET name = c.name FROM public.regions r\n"
                     "  WHERE r.id = c.region_id AND r.country_code = 'IN';\n"
                     "END $backfill$;\n")
    print(f"Wrote {len(records)} municipal polygons")


if __name__ == "__main__":
    build(*map(Path, sys.argv[1:]))
