# India discovery release handoff · 11 December 2026

## Production rollout · 12 December

The owner approved the rollout. Production now records migrations 360 and 361. Read-back confirmed that all four discovery functions and their execute permissions match staging, including the compatibility function for installed apps. No eligible saved city still needed repair. The Android update is version `1.1.4+50600`. Publish the website copy after confirming that the update is available in India.

**11 December decision.** The location update passed staging. The owner deferred production work until the morning of **12 December, India time**. Confirm the rollout with the owner when work resumes. The production deployment, Play submission, website publication and GitHub push for this update are pending.

## Where the work stands

| Surface | Verified state on 11 December |
| --- | --- |
| Android | Google Play India is on `1.1.3+50500`. The OnePlus ran a staging APK with the new screens. Its arm64 split reports `52500` for base code `50500`. A signed production bundle with a new base version code is pending. |
| Database | Staging has [360, free India discovery](../supabase/migrations/360_free_india_discovery.sql) and [361, saved city repair](../supabase/migrations/361_restore_missing_saved_city_details.sql). A read-only check found neither version in production. |
| Git | At handoff, local `main` and its `origin/main` tracking ref pointed to `06c2222`. The candidate includes uncommitted changes and untracked migrations and tests. Resume in the existing checkout and review `git status` before packaging. |
| Website and store | English, Hindi and Urdu website and Play listing copy are prepared locally. The live pricing page still lists nationwide, state and city filters under Premium. The live Google Play badges open the correct India listing. |
| Admin | The release diff contains no `admin/` changes. The backend enforces discovery eligibility and location entitlements. |

## What was tested

- **Signup and discovery.** A new staging profile reached Discover at 40% completion. Across India is the default. State, city, village, Same City and Same State searches are free. Distance radius and trust filters require Premium. Existing photo, visibility and block rules still apply. A selected place can correctly return zero profiles.
- **Male account, OnePlus.** Across India showed Mumbai and Hyderabad. Maharashtra narrowed the feed to Mumbai and Pune. An explicit Pune filter kept showing Pune after moving the home location between Kurnool and Mana. A temporary village match appeared under both Same City and the explicit Mana filter.
- **Female account, same OnePlus.** A separate staging installation used a disposable free female session and the normal app entry point. With Mana selected, moving her home from Pune to Hyderabad and back kept the same two male village cards. Both appeared at the center of the carousel. A female fixture in Mana was excluded. Same City followed the saved home. Reopening Edit Profile confirmed the saved city. This run covered authenticated discovery and editing. Earlier staging runs exercised signup and login.
- **Edit Profile repairs.** The Save button previously covered the form. Its layout was fixed and verified on the phone. Saving and reopening preserves names containing commas, including `Mana (Joshimath, Chamoli)`. Migration 361 recovers missing display details from the verified directory city. The phone showed the restored city after a cold start. The [database regression test](../supabase/tests/saved_city_details_test.sql) covers incomplete signups, conflicting selections, complete locations and reapplying the repair.
- **Checks and cleanup.** Flutter analysis passed. The suite passed 1,374 tests, with one authenticated test skipped in the ordinary run. It passed separately across 72 city and village searches. Filter layout and copy checks cover all ten app locales. Secret scanning and migration validation passed. All 29 website, app-link and listing checks passed. The six temporary accounts and their profiles and images were removed after the female run, together with the separate test installation. The original staging account was left in Kurnool with Across India selected.

## Morning rollout

1. Review the candidate by path. Include both new migrations, the database regression test and the filter widget test. Keep unrelated local files out of the release commit. Check the highest version code across Play tracks, choose a higher unused base code, and build and verify the signed production AAB using the handbook procedure.
2. Inspect the migration plan for the target. **Staging** has six historical expansion entries, 267–272. The hosted staging dry-run job reconstructs those files from the parked commit. **Production** records 346 and 347 under timestamped versions with matching migration names. Preserve those entries. The intended production changes are **360 and 361**. After approval, apply those two and verify their recorded versions and the saved-location repair.
3. With owner approval, push the reviewed changes to GitHub `main`, check CI including the hosted staging migration dry run, and submit the signed India update on the agreed Play track. Review the three listings and prepare **update-specific release notes**. The initial-release notes belong to the previous public build. Record the uploaded version and release tag.
4. Once the updated app is available to users in India, publish the prepared `site/` copy. Check the English, Hindi and Urdu homepages, pricing, Hyderabad page and their download links. Verify that the live pages describe free geographic search, Premium distance radius, and the advice to wait before purchasing if few profiles match. Verify the sitemap and `llms.txt`, run `node tool/indexnow_submit.mjs`, and record the live build and website deployment here.

The [project handbook](../docs/HANDBOOK.md) contains the build, deployment and approval rules.
