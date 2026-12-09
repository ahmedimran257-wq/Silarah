"""Add geocoded India settlements to freshly built GeoNames search shards.

Usage: build_india_places.py IN.zip, then this script with the HOT India
GeoPackage, LGD districts GeoJSON, SBM urban polygons and LGD villages GeoJSONL.
Shapely 2 is needed only to read source geometry, never by the app or server.
"""
import argparse
import collections
from contextlib import closing
import gzip
import hashlib
import json
from pathlib import Path
import re
import sqlite3
import tempfile

from shapely import STRtree, from_wkb
from shapely.geometry import shape

from build_india_places import OUT, key, shard


def district_lookup(path):
    shapes, labels = [], []
    with path.open(encoding="utf-8-sig") as stream:
        for line in stream:
            line = line.strip().rstrip(",")
            if not line.startswith('{ "type": "Feature",'):
                continue
            feature = json.loads(line)
            props = feature["properties"]
            if not feature.get("geometry"): continue
            shapes.append(shape(feature["geometry"]))
            labels.append((props["stname"], props["dtname"]))
    if len(shapes) < 700:
        raise ValueError("Incomplete LGD district boundary file")
    tree = STRtree(shapes)
    def locate(point):
        hits = tree.query(point, predicate="intersects")
        return labels[hits[0]] if len(hits) else ("", "")
    return locate


def osm_places(path):
    with closing(sqlite3.connect(path)) as db:
        for row in db.execute("""SELECT geom,id,name_en,name_latin,name,name_hi,adm1_name,adm2_name,
                adm3_name,population,place FROM populated_places WHERE place IN
                ('city','town','village','hamlet','locality','suburb','neighbourhood','quarter')
                AND (name IS NOT NULL OR name_en IS NOT NULL)"""):
            geom, osm_id, en, latin, native, hindi, state, district, sub, pop, kind = row
            # OGC GeoPackage header followed by WKB. Envelope size depends on flags.
            offset = 8 + (0,32,48,48,64)[(geom[3] >> 1) & 7]
            g = from_wkb(geom[offset:])
            if g.is_empty: continue
            point = g if g.geom_type == "Point" else g.representative_point()
            try: population = int(str(pop).replace(",",""))
            except ValueError: population = 0
            yield ("osm:" + osm_id, en or latin or native, [en, latin, native, hindi], state, district,
                   sub, point, population, kind)


def official_places(path, urban):
    with path.open(encoding="utf-8-sig") as stream:
        for line in stream:
            feature = json.loads(line)
            props = feature["properties"]
            official = (props.get("ulbnm") if urban else props.get("vilname11")) or ""
            soi = str(props.get("vilnam_soi") or "").strip()
            name = str(official).strip() or soi
            name = re.sub(r"\s*\((?:CT|Part|OG)\)\s*$", "", name, flags=re.I).rstrip("*").strip()
            if not name or not feature.get("geometry"): continue
            geom = shape(feature["geometry"])
            if geom.is_empty: continue
            point = geom.representative_point()
            name = name.title() if name.isupper() else name
            identity = props.get("ulbcode") if urban else props.get("vil_lgd") or props.get("vilcode11")
            # Multipart municipal exports sometimes reuse an ID. Include the
            # original feature ID so distinct source features remain selectable.
            source_id = str(identity or "") + "/" + str(props.get("OBJECTID") or props.get("objectid") or feature.get("id") or "")
            yield (("sbm:" if urban else "lgd:") + source_id, name, [name, official, soi], props.get("stnm") or props.get("stname"),
                   props.get("distnm") or props.get("dtname"), props.get("sdtname"), point, 0, "town" if urban else "village")


def build(args):
    manifest = json.loads((OUT/"index.json").read_text("utf-8"))
    if "supplement" in manifest: raise ValueError("First rebuild the base from IN.zip")
    lookup = district_lookup(args.districts)
    codes = {key(n): c for c,n in manifest["states"].items()}
    codes.update({"nct of delhi":"07","jammu kashmir":"12","andaman nicobar islands":"01",
                  "andaman nicobar":"01", "dadra nagar haveli":"52","daman diu":"52",
                  "dadra nagar haveli daman diu":"52","uttaranchal":"39","orissa":"21",
                  "pondicherry":"22"})
    # Spill the supplementary index to disk, keeping only one search shard in memory.
    with tempfile.TemporaryDirectory() as tmp, closing(sqlite3.connect(Path(tmp)/"places.db")) as db:
        db.execute("create table rows (bucket text, value text)")
        for source in (osm_places(args.osm), official_places(args.urban, True), official_places(args.villages, False)):
            for ident, name, aliases, state, district, sub, point, pop, kind in source:
                if not name or not 2 <= len(name) <= 100 or not (6 <= point.y <= 38 and 68 <= point.x <= 98):
                    continue
                code = codes.get(key(state or ""))
                if not code or not (district or "").strip():
                    local_state, local_district = lookup(point)
                    code = code or codes.get(key(local_state))
                    district = district or local_district
                if not code: continue
                district = str(district or "").strip()
                if district.isupper(): district = district.title()
                if sub and key(sub) not in {key(name), key(district)}:
                    district = ", ".join(label for label in [sub.strip(), district] if label)
                terms = {key(n) for n in aliases if n}
                # A known alternate spelling can also be the final word,
                # e.g. Bhoodan Pochampally. Retain the complete town name.
                terms.update(n.rsplit(" ",1)[-1] for n in list(terms) if " " in n and len(n.rsplit(" ",1)[-1])>=5)
                terms.update(n.replace("oo","u") for n in list(terms) if "oo" in n)
                buckets = collections.defaultdict(list)
                for term in sorted(t for t in terms if 2 <= len(t) <= 80):
                    buckets[shard(term)].append(term)
                if not buckets: continue
                for bucket, names in buckets.items():
                    entry=[names,ident,name,code,district,round(point.y,5),round(point.x,5),pop or 0]
                    db.execute("insert into rows values (?,?)",(bucket,json.dumps(entry,ensure_ascii=False,separators=(",",":"))))
        db.execute("create index rows_bucket on rows(bucket)")
        counts = dict(db.execute("""
            SELECT substr(id, 1, instr(id, ':') - 1), count(DISTINCT id)
            FROM (SELECT json_extract(value, '$[1]') AS id FROM rows) GROUP BY 1
        """))
        for bucket, in db.execute("select distinct bucket from rows"):
            path = OUT/(bucket+".gz")
            base = json.loads(gzip.decompress(path.read_bytes())) if bucket in manifest["shards"] else []
            base.extend(json.loads(item[0]) for item in db.execute("select value from rows where bucket=? order by rowid",(bucket,)))
            packed = gzip.compress(json.dumps(base,separators=(",",":"),ensure_ascii=False).encode(),compresslevel=7,mtime=0)
            path.write_bytes(packed)
            manifest["shards"][bucket]=hashlib.sha256(packed).hexdigest()
    if min(counts.get("osm",0),counts.get("lgd",0)) < 100000 or counts.get("sbm",0) < 3000:
        raise ValueError(f"Incomplete supplementary sources: {counts}")
    manifest["supplement"]=dict(counts)
    manifest["license"]="ODbL 1.0 (combined index); source attributions in NOTICE.md"
    manifest["shards"] = dict(sorted(manifest["shards"].items()))
    manifest["inputs"] = {}
    for path in (args.osm, args.districts, args.urban, args.villages):
        with path.open("rb") as stream:
            manifest["inputs"][path.name] = hashlib.file_digest(stream, "sha256").hexdigest()
    (OUT/"index.json").write_text(json.dumps(manifest,indent=2,ensure_ascii=False)+"\n",encoding="utf-8")
    print("Supplementary geographic records:",dict(counts))


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    for name in ("osm","districts","urban","villages"):
        parser.add_argument(name,type=Path)
    build(parser.parse_args())
