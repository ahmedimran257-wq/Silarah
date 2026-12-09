import { searchIndianPlaces, searchIndianStates } from "./india.ts";
import manifest from "./india/index.json" with { type: "json" };

Deno.test("the packaged directory returns coordinates, homonyms, and Indian states", async () => {
  const files = new Map<string, string>(
    Object.entries(manifest.shards).map(([key, digest]) => [digest, key]),
  );
  const read = async (hash: string, span?: number[]) => {
    const name = files.get(hash);
    if (!name) throw new Error("Missing local search shard");
    const bytes = await Deno.readFile(
      new URL("./india/" + name + ".gz", import.meta.url),
    );
    return span ? bytes.subarray(span[0], span[0] + span[1]) : bytes;
  };
  if (
    Object.keys(manifest.states).length !== 36 ||
    searchIndianStates("India", 15).length
  ) {
    throw new Error("Invalid Indian state directory");
  }
  for (
    const [query, state, district] of [
      ["Rakhigarhi Haryana", "Haryana", "hisar"],
      ["Mawlynnong Meghalaya", "Meghalaya", "east khasi"],
      ["Raghurajpur Odisha", "Odisha", "puri"],
      ["Poompuhar Tamil Nadu", "Tamil Nadu", "mayiladuthurai"],
      [
        "Wandoor Andaman and Nicobar Islands",
        "Andaman and Nicobar Islands",
        "andaman",
      ],
      ["Aru Jammu and Kashmir", "Jammu and Kashmir", "anantnag"],
    ]
  ) {
    const results = await searchIndianPlaces(query, 15, read);
    if (
      !results.some((f) =>
        f.properties.state === state &&
        f.properties.county.toLowerCase().includes(district) &&
        f.geometry.coordinates.every(Number.isFinite)
      )
    ) {
      throw new Error("Missing " + query + " / " + district);
    }
  }
  const repeated = await searchIndianPlaces("Anantapur Telangana", 15, read);
  for (const spelling of ["హైదరాబాద్", "హైదరాబాదు"]) {
    const results = await searchIndianPlaces(spelling + " Telangana", 15, read);
    if (
      !results.some((p) =>
        p.properties.name === "Hyderabad" && p.properties.state === "Telangana"
      )
    ) {
      throw new Error("Missing Telugu spelling " + spelling);
    }
  }
  const districts = new Set(
    repeated.filter((f) => f.properties.name === "Anantapur").map((f) =>
      f.properties.county
    ),
  );
  if (districts.size < 2) throw new Error("Lost distinct same-name villages");
});
