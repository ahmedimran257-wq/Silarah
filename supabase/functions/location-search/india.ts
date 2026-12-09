import manifest from "./india/index.json" with { type: "json" };

type Place = [
  names: string[],
  id: number | string,
  name: string,
  state: string,
  district: string,
  lat: number,
  lon: number,
  population: number,
];

function normalize(value: string): string {
  return value.toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "")
    .normalize("NFC").replace(/[^\p{L}\p{M}\p{N}]+/gu, " ").trim();
}

const states: Record<string, string> = manifest.states;
export function searchIndianStates(input: string, limit: number) {
  const term = normalize(input);
  return Object.entries(states).filter(([, name]) =>
    normalize(name).includes(term)
  )
    .slice(0, limit).map(([code, name]) => ({
      type: "Feature",
      properties: {
        name,
        osm_id: "state-" + code,
        osm_key: "place",
        osm_value: "state",
        countrycode: "IN",
        country: "India",
      },
    }));
}
const shards: Record<string, string> = manifest.shards;
type Span = number[];
const ranges: Record<string, Record<string, Span>> = manifest.ranges;
type ReadShard = (
  digest: string,
  span?: Span,
) => Promise<Uint8Array<ArrayBuffer>>;
type DirectoryFeature = {
  type: string;
  properties: {
    name: string;
    state: string;
    county: string;
    country: string;
    countrycode: string;
    osm_id: string;
    osm_key: string;
    osm_value: string;
    attribution: string;
  };
  geometry: { type: string; coordinates: number[] };
};
const cache = new Map<string, Promise<Place[]>>();
const stateSuffixes = Object.entries(states)
  .map(([code, name]) => ({ code, suffix: " " + normalize(name) }))
  .sort((a, b) => b.suffix.length - a.suffix.length);

// Build 50500 appends the selected state to the query. An exact city name such
// as "New Delhi" can also end in a state, so callers without an explicit state
// get the literal match as well as matches for a state-qualified search.
async function candidates(query: string, read: ReadShard, state?: string) {
  const bucket = /^[a-z]/.test(query)
    ? query[0] + String((query.codePointAt(1) ?? 32) % 8)
    : "other";
  const digest = shards[bucket];
  if (!digest) return [];
  const byState = ranges[bucket];
  if (state && !byState[state]) return [];
  const cacheKey = digest + (state ?? "");
  let loaded = cache.get(digest) ?? cache.get(cacheKey);
  if (!loaded) {
    const decode = async (bytes: Uint8Array<ArrayBuffer>) =>
      await new Response(
        new Blob([bytes]).stream().pipeThrough(new DecompressionStream("gzip")),
      ).json() as Place[];
    loaded = (async () => {
      if (state) return await decode(await read(digest, byState[state]));
      const bytes = await read(digest);
      const groups = await Promise.all(
        Object.values(byState).map(([offset, size]) =>
          decode(bytes.subarray(offset, offset + size))
        ),
      );
      return groups.flat();
    })();
    if (cache.size >= 3) cache.delete(cache.keys().next().value!);
    cache.set(cacheKey, loaded);
    loaded.catch(() => {
      if (cache.get(cacheKey) === loaded) cache.delete(cacheKey);
    });
  }
  const rows = await loaded;
  const matches: { row: Place; rank: number }[] = [];
  const compact = query.replaceAll(" ", "");
  for (const row of rows) {
    if (state && row[3] !== state) continue;
    const byDistrict = row[0].some((name) =>
      query.startsWith(name + " ") &&
      normalize(row[4]).includes(query.slice(name.length + 1))
    );
    const exactAlias = row[0].some((name) =>
      name.replaceAll(" ", "") === compact
    );
    if (
      !exactAlias && !byDistrict &&
      !row[0].some((name) => name.startsWith(query))
    ) continue;
    let rank = 2;
    if (normalize(row[2]) === query) rank = 0;
    else if (exactAlias || byDistrict) rank = 1;
    matches.push({ row, rank });
  }
  return matches;
}

export async function searchIndianPlaces(
  input: string,
  limit: number,
  read: ReadShard,
) {
  const query = normalize(input);
  if (query.length < 2) return [];
  const suffix = stateSuffixes.find((s) => query.endsWith(s.suffix));
  const matches = await candidates(query, read, suffix?.code);
  if (suffix) {
    const city = query.slice(0, -suffix.suffix.length);
    if (city.length >= 2) {
      matches.push(...await candidates(city, read, suffix.code));
    }
  }
  const term = suffix ? query.slice(0, -suffix.suffix.length) : query;
  // Telugu loan names can be written with a final consonant or its traditional
  // short u, e.g. హైదరాబాద్ and హైదరాబాదు. Prefer the user's exact spelling.
  const spelling = term.endsWith("్")
    ? term.slice(0, -1) + "ు"
    : term.endsWith("ు")
    ? term.slice(0, -1) + "్"
    : term.replaceAll("oo", "u");
  if (spelling !== term) {
    for (const match of await candidates(spelling, read, suffix?.code)) {
      matches.push({ ...match, rank: match.rank + 3 });
    }
  }
  matches.sort((a, b) =>
    a.rank - b.rank || b.row[7] - a.row[7] ||
    a.row[2].length - b.row[2].length ||
    String(a.row[1]).localeCompare(String(b.row[1]))
  );
  const seen = new Set<string | number>();
  const displayed: Place[] = [];
  const features: DirectoryFeature[] = [];
  for (const { row } of matches) {
    const [, id, name, state, district, lat, lon] = row;
    if (seen.has(id)) continue;
    seen.add(id);
    // Different sources can describe the same settlement. Keep same-name
    // places at different points and never collapse two rows from one source.
    const source = typeof id === "number" ? "geonames" : id.split(":")[0];
    if (
      displayed.some((previous) => {
        const oldId = previous[1];
        const oldSource = typeof oldId === "number"
          ? "geonames"
          : oldId.split(":")[0];
        return oldSource !== source && previous[3] === state &&
          normalize(previous[2]) === normalize(name) &&
          Math.abs(previous[5] - lat) < 0.012 &&
          Math.abs(previous[6] - lon) < 0.012;
      })
    ) continue;
    displayed.push(row);
    features.push({
      type: "Feature",
      properties: {
        name,
        state: states[state],
        county: district,
        country: "India",
        countrycode: "IN",
        // The installed client reads this geocoder shape, including osm_id.
        osm_id: typeof id === "number" ? "geonames-" + id : id,
        osm_key: "place",
        osm_value: "locality",
        attribution: source === "osm"
          ? "© OpenStreetMap contributors"
          : source === "geonames"
          ? "GeoNames"
          : source === "lgd"
          ? "LGD"
          : "SBM Urban",
      },
      geometry: { type: "Point", coordinates: [lon, lat] },
    });
    if (features.length >= limit) break;
  }
  return features.map((feature) => {
    const { name, state, county } = feature.properties;
    const peers = features.filter((other) =>
      other.properties.state === state &&
      normalize(other.properties.name) === normalize(name)
    );
    if (peers.length < 2) return feature;
    const ambiguous = !county ||
      peers.filter((other) => other.properties.county === county).length > 1;
    const qualifier = ambiguous
      ? [
        county,
        feature.geometry.coordinates.slice().reverse().map((n) => n.toFixed(4))
          .join(", "),
      ].filter(Boolean).join(" · ")
      : county;
    // The shipped client drops all provider rows that share a cached name
    // and state. Qualify homonyms for display while signing the actual name.
    return {
      ...feature,
      properties: {
        ...feature.properties,
        display_name: name + " (" + qualifier + ")",
      },
    };
  });
}
