"""Time synthetic Discovery pages in a rolled-back staging transaction."""

import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
STAGING = "ykmgkrveucslglxvcyss"
FIXTURE = ROOT / "supabase/tests/inactivity_discovery_test.sql"

# The fixture creates an authenticated viewer, marks test accounts before
# profile creation and checks that every result belongs to the isolated batch.
MEASURE = """
CREATE TEMP TABLE timings(plan text, i integer, ms numeric, payload jsonb);
DO $measure$
DECLARE
  started timestamptz;
  result jsonb;
  first_page jsonb;
  filters jsonb;
  scenario text;
  after_row jsonb;
BEGIN
  PERFORM pg_temp.sign_in('viewer');
  first_page := pg_temp.page('{}',3);
  FOREACH scenario IN ARRAY ARRAY['first','cursor','state','empty'] LOOP
    filters := CASE scenario
      WHEN 'state' THEN '{"state_name":"Telangana"}'::jsonb
      WHEN 'empty' THEN '{"state_name":"Kerala"}'::jsonb
      ELSE '{}'::jsonb END;
    after_row := CASE WHEN scenario='cursor' THEN first_page->2 END;
    FOR k IN 0..12 LOOP
      started := clock_timestamp();
      result := pg_temp.page(filters,10,after_row);
      INSERT INTO timings VALUES
        (scenario,k,1000*extract(epoch FROM clock_timestamp()-started),result);
    END LOOP;
  END LOOP;
END $measure$;
SELECT plan, min(jsonb_array_length(payload)) AS cards,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY ms))::numeric,2) AS med,
       round((percentile_cont(0.95) WITHIN GROUP (ORDER BY ms))::numeric,2) AS p95,
       count(*) AS n, count(DISTINCT payload) AS variants
FROM timings WHERE i>0 GROUP BY plan ORDER BY plan;
ROLLBACK;
"""


def main() -> None:
    setup, marker, _ = FIXTURE.read_text(encoding="utf-8").partition("DO $test$")
    last = "(26, 'incognito', 0)"
    if (not marker or setup.count(last) != 1 or STAGING not in setup
            or "BEGIN;" not in setup or "COMMIT;" in setup.upper()
            or "IF configured_url IS NOT NULL AND" not in setup):
        raise SystemExit("Review the staging fixture before benchmarking.")
    setup = setup.replace("IF configured_url IS NOT NULL AND",
                          "IF configured_url IS NULL OR", 1)
    setup = setup.replace(last, last + "\n  UNION ALL SELECT n, 'extra_'||n, n%28"
                          " FROM generate_series(27,86) n")
    with tempfile.TemporaryDirectory() as tmp:
        sql = Path(tmp) / "discovery.sql"
        sql.write_text(setup + MEASURE, encoding="utf-8")
        run = subprocess.run(
            ["supabase", "db", "query", f"--remote={STAGING}", "--yes",
             "--file", str(sql), "--output", "json"],
            cwd=ROOT, capture_output=True, text=True, encoding="utf-8", timeout=120,
        )
    if run.returncode:
        raise SystemExit("Staging benchmark failed. Check CLI login and the fixture.")
    rows = json.loads(run.stdout)["rows"]
    expected = {"cursor": 10, "first": 10, "state": 10, "empty": 0}
    if len(rows) != 4 or {r["plan"]: r["cards"] for r in rows} != expected:
        raise SystemExit("Unexpected result counts.")
    for row in rows:
        if row["n"] != 12 or row["variants"] != 1:
            raise SystemExit("Unstable Discovery response.")
        print(f"{row['plan']:8}  median {row['med']} ms   p95 {row['p95']} ms")


if __name__ == "__main__":
    main()
