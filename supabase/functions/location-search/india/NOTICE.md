# India place directory

The compressed search index in this directory is available under the
[Open Database License 1.0](https://opendatacommons.org/licenses/odbl/1-0/). It
contains public geographic records. Multiple sources can describe the same
place.

| Source                                                                                                                                                            | Use                                                                                                           |
| ----------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| [GeoNames India extract](https://download.geonames.org/export/dump/IN.zip), [CC BY 4.0](https://www.geonames.org/export/)                                         | Populated places, coordinates, administrative names, alternate spellings and population                       |
| [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), [HOT India populated places](https://data.humdata.org/dataset/hotosm_ind_populated_places) | Named settlements and local-language names. The HOT export includes administrative labels.                    |
| [Local Government Directory, Survey of India, and Swachh Bharat Mission Urban via India Geodata](https://yashveeeeeeer.github.io/india-geodata/)                  | Village names, village and municipal boundaries. Each mapped settlement uses a point inside its own boundary. |
| [NIC Bharatmaps LGD districts via bharatlas](https://bharatlas.com/view/lgd_districts), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)                 | State and district assignment for source records missing administrative labels                                |

[Census of India 2011, Office of the Registrar General](https://censusindia.gov.in/nada/index.php/catalog/42648)
supplies additional town spellings. These are joined by census location code and
state to the corresponding village or municipality.

Source hashes and counts are in `index.json`. Counts refer to source records.
They include overlaps. The index folds accents, preserves Indian scripts and
includes alternate spellings supplied by the sources.

The municipal matching areas in migration 356 use the Census, SBM Urban and
GeoNames inputs above. Rebuild them with
`python tool/build_municipal_matching_areas.py PC11_TV_DIR.xlsx SBM_ULBs.geojsonl IN.zip`
and Shapely 2. A GeoNames city inside a municipal boundary can contribute its
current name when its own names include an official town name. The database
recognizes a municipality only when both its name and its interior boundary
match. Unclassified places retain their individual city IDs for matching.

Migration 357 adds municipal interiors from the LGD extract. To rebuild it,
append `LGD_Villages.geojsonl` to the migration 356 command. Only boundaries
with a matching Census town code and state are included. Migration 359 shares
verified names across the mapped parts of each Census town. Village and ward
names on individual parts do not become aliases for the municipality.

To rebuild, run `python tool/build_india_places.py IN.zip`. Extract the HOT
GeoPackage and the India Geodata village and urban GeoJSONL files. With Shapely
2 installed, run
`python tool/extend_india_places.py populated_places.gpkg LGD_Districts.geojson SBM_ULBs.geojsonl LGD_Villages.geojsonl`.
Finally run
`python tool/package_india_places.py PC11_TV_DIR.xlsx SBM_ULBs.geojsonl LGD_Villages.geojsonl`.
The service reads a single compressed state range when signup supplies a state.

Before deploying the function to an environment, run
`python tool/publish_india_places.py <project-ref>`. The uploader verifies every
object against the local index. File names are content hashes so the previous
function keeps working during an upload or rollback. Apply migrations 353 and
354 and deploy `location-search` to the same project. The live staging test
exercises the Flutter services used by the released app.
