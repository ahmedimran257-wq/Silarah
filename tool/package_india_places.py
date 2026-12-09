"""Add verified Census town aliases and pack state-specific byte ranges.

Run after extend_india_places.py. Requires the ORGI 2011 Location Code
Directory XLSX and the same SBM and LGD GeoJSONL inputs as the extension.
"""
from collections import defaultdict
import gzip
import hashlib
import json
from pathlib import Path
import re
import sys
from xml.etree import ElementTree as ET
from zipfile import ZipFile

from build_india_places import OUT, key, shard


def official_towns(path):
    towns = {}
    with ZipFile(path) as workbook:
        with workbook.open("xl/sharedStrings.xml") as shared:
            strings = ["".join(si.itertext()) for si in ET.parse(shared).getroot()]
        with workbook.open("xl/worksheets/sheet1.xml") as sheet:
            for _, row in ET.iterparse(sheet, events=("end",)):
                if not row.tag.endswith("}row"):
                    continue
                values = []
                for cell in row:
                    value = cell.findtext("{*}v")
                    if value is not None:
                        values.append(strings[int(value)] if cell.get("t") == "s" else value)
                row.clear()
                if len(values) != 5:
                    continue
                state, _, _, code, name = values
                if not code.isdigit() or code == "000000":
                    continue
                if code < "800000" and not re.search(r"\(CT\b", name, re.I):
                    continue
                # Civic status is printed in parentheses after the town name.
                name = re.split(r"\s*\((?:CT|NT\b|M\b|MC|NPP|NP\b|TC\b|TP\b|CB\b|MB\b|NAC|NCT|CANTT|PART|OG\b|NA\b|CMC|ST\b|TMC|ITS)", name, flags=re.I)[0].strip()
                towns.setdefault(code, (state, name))
    if len(towns) < 7900:
        raise ValueError("Incomplete official town directory")
    return towns


def verified_aliases(census, urban, villages):
    towns = official_towns(census)
    aliases = {}
    for path, prefix in ((urban, "sbm"), (villages, "lgd")):
        with path.open(encoding="utf-8-sig") as stream:
            for line in stream:
                feature = json.loads(line)
                p = feature["properties"]
                code = str(p.get("ulbcode" if prefix == "sbm" else "vilcode11") or "")
                if code not in towns:
                    continue
                old_state, name = towns[code]
                state = str(p.get("stcode" if prefix == "sbm" else "stcode11") or "").zfill(2)
                if state != old_state and (old_state, state) not in {("28", "36"), ("01", "38"), ("25", "26")}:
                    continue
                identity = p.get("ulbcode") if prefix == "sbm" else p.get("vil_lgd") or p.get("vilcode11")
                fid = p.get("OBJECTID") or p.get("objectid") or feature.get("id") or ""
                aliases[f"{prefix}:{identity or ''}/{fid}"] = key(name)
    return aliases


def package(census, urban, villages):
    manifest = json.loads((OUT / "index.json").read_text("utf-8"))
    if "ranges" in manifest or "supplement" not in manifest:
        raise ValueError("Rebuild the base and supplementary directories first")
    for source in (urban, villages):
        with source.open("rb") as stream:
            if hashlib.file_digest(stream, "sha256").hexdigest() != manifest["inputs"][source.name]:
                raise ValueError("Expected the same geometry extract used by extend_india_places.py")
    aliases = verified_aliases(census, urban, villages)
    pending = defaultdict(dict)
    # Rows contain just the aliases assigned to their bucket. Spool additions
    # separately because an official spelling can start with a different letter.
    for bucket in manifest["shards"]:
        rows = json.loads(gzip.decompress((OUT / (bucket + ".gz")).read_bytes()))
        for row in rows:
            alias = aliases.get(row[1])
            if alias and 2 <= len(alias) <= 80:
                pending[shard(alias)][row[1]] = [[alias], *row[1:]]

    manifest["ranges"] = {}
    for bucket in sorted(set(manifest["shards"]) | set(pending)):
        path = OUT / (bucket + ".gz")
        rows = json.loads(gzip.decompress(path.read_bytes())) if bucket in manifest["shards"] else []
        extra = pending[bucket]
        for row in rows:
            addition = extra.pop(row[1], None)
            if addition and addition[0][0] not in row[0]:
                row[0].append(addition[0][0])
        rows.extend(extra.values())
        groups = defaultdict(list)
        for row in rows:
            groups[row[3]].append(row)
        parts = []
        offset = 0
        ranges = {}
        for state, records in sorted(groups.items()):
            part = gzip.compress(json.dumps(records, separators=(",", ":"), ensure_ascii=False).encode(), compresslevel=7, mtime=0)
            parts.append(part)
            ranges[state] = [offset, len(part)]
            offset += len(part)
        packed = b"".join(parts)
        path.write_bytes(packed)
        manifest["shards"][bucket] = hashlib.sha256(packed).hexdigest()
        manifest["ranges"][bucket] = ranges
    with census.open("rb") as stream:
        manifest["census_town_aliases_source_sha256"] = hashlib.file_digest(stream, "sha256").hexdigest()
    (OUT / "index.json").write_text(json.dumps(manifest, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")
    print(f"Packaged {len(manifest['shards'])} national objects with indexed state ranges")


if __name__ == "__main__":
    package(*map(Path, sys.argv[1:]))
