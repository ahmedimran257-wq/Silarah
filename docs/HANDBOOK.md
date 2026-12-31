# Silarah project handbook

The one page to read before working on Silarah. It describes how the project
is run, where everything lives and the rules the owner has set, so nobody has
to explain them again. Setup details live in [README.md](../README.md) and
[CONFIGURATION.md](../CONFIGURATION.md).

This repository is **public**. Never commit secrets, passwords, personal email
addresses, test-account credentials or member data. Private operational notes
(accounts, IDs, test fixtures) live outside Git: in Claude's local memory for
this project, or an optional git-ignored `CLAUDE.local.md`.

## 1. What Silarah is

A Muslim matrimony app for India, built for serious nikah introductions:
private photos, optional wali (guardian) mode, interest-first chat, private
voice calls between matches (never recorded, no phone numbers), photo
verification with human review, women message and answer calls free,
sign-in with a verified email or Continue with Google.

- Android app (Flutter), package `com.silarah.app`.
- Backend: Supabase (Postgres, Auth, Storage, Edge Functions).
- Payments: Google Play Billing through RevenueCat (Premium subscriptions,
  voice-call minute packs as consumables).
- Voice calls: Stream Video (audio only, Mumbai region), ringing through
  Silarah's own FCM, native ring screen. Spec: [voice_calling_spec.md](voice_calling_spec.md),
  member rules: [voice_calling_member_rules.md](voice_calling_member_rules.md).
- Staff admin panel: `admin/` (Next.js on Cloudflare Workers, admin.silarah.com).
  Its **Money** page (super admins, migration 348) keeps the books: the
  RevenueCat webhook books every payment and refund, the owner adds running
  costs and Google payouts, and the page shows profit, the payout check, the
  GST limit tracker and spreadsheets for the accountant.
- Public website: `site/` (silarah.com) and `site-app/` (app.silarah.com),
  Cloudflare Pages.

## 2. Status (31 December 2026)

### Server and admin handoff

**Migration 386 is live on staging and production.** The installed SQL,
function definitions and permissions match. No app, website or Edge
Function deployment is needed. Commit `babb97d` contains the migration and
regression tests. Keep both projects' migration histories intact. The notes
on versions 267–272 and 346–347 below still apply.

Discovery reads the boost flag and expiry from the profile it already
joined. Keep the rank projection separate from the cursor comparison so
the database can reuse the score. System health groups the latest 30,000
run IDs once for all jobs, then looks up each last run by primary key.
The staff check, error redaction and failure window are unchanged.

In one staging transaction the old and new responses matched for all four
synthetic Discovery scenarios and the scheduled jobs list. Median database
time dropped from 38 to 27 ms for a later page and from 186 to 12 ms for
the job list. First pages and state filters were about the same. These
measurements exclude network and rendering time. With 200 synthetic profiles,
all 44 pages across six browse modes matched the previous version. Rerun
`python tool/benchmark_staging_discovery.py` and the rollback suites
`inactivity_discovery_test.sql`, `job_history_test.sql` and
`staff_alerts_test.sql` under `supabase/tests/` on staging.

Verification covered 1,181 checks in 44 staging suites and 1,948 Flutter
tests, including 72 authenticated location selections. The 200-profile
transaction rolled back and the separate location account and sessions
were removed. The production comparison found identical scheduled job
results and boost calculations. The query plan read the history window
once. No schedules, purchase rules or profile visibility rules changed.

**Admin dependencies.** The audit on `babb97d` flagged the admin tooling.
The follow-up updates the lockfile and limits the glob override to OpenNext's
14.x dependency and the ws override to the affected Miniflare version.
Keep js-yaml on the patched 4.x line. Revisit the overrides when upgrading
OpenNext or Wrangler. Run `npm ci`, `npm audit`, the admin tests and
`npx opennextjs-cloudflare build` from `admin/` before removing them.
Use `npx wrangler deploy --dry-run` to check packaging without publishing.
The dependency update is for the next admin build. It does not change
the deployed Worker.

### Android releases and previous deployments

**India 1.2.6 (51800) signup hotfix.** In 51700 the app still required four
lifestyle answers that had moved to Edit Profile. Step 4 now uses one rule
for Continue, Retry and resume. Deen level and a yes or no answer about
daily prayers are required. Signup saves the optional revert and religious
leadership answers and preserves existing lifestyle details. Members can
update and continue with the same account. No database migration is needed.

Run `flutter test test/signup_and_photo_badge_test.dart` and the rollback
test `supabase/tests/fast_signup_identity_test.sql` on staging. For a phone
run, `tool/build_india_pilot.ps1 -SignupStepTest` builds a staging-only
test app with fictional profiles and simulated HTTP. Check for eight distinct
`SILARAH_SIGNUP_OK` lines and restore the normal staging build afterward.

**India 1.2.5 (51700).** The owner approved the India release. Check Play
Console for review status and availability. The compact Discover list counts a
fresh profile only after a settled two-second exposure. Test private media,
fast taps, saved profiles, hide and undo, and large text in both directions.
Bios use upright Inter. Diet, smoking, vaping and hookah are optional in
Edit Profile. Photo privacy precedes upload. A main photo remains mandatory.

Migrations 384 and 385 are installed on staging and production. Migration
384 adds the masked, audited directory RPC
`admin_user_directory_keyset_v2`. Deploy it before the matching admin UI.
An account without a profile, unfinished signup, pending deletion and a
paused profile have different states. Calendar-day metrics use India time.
The active-user metric still covers the last 24 hours.

Migration 385 prevents no-op photo saves and cleanup of inactive
uploads from invalidating a reviewed badge. A new or removed primary photo,
a move out of the primary slot, and a safety restriction still pause it.
Never restore a paused badge from the row ID alone. Require a new review.
Run `supabase/tests/admin_signup_visibility_test.sql` and
`supabase/tests/verified_primary_photo_guard_test.sql` on staging. Both
roll back synthetic data.

My Profile now groups Edit and View with the member's identity. Saved
profiles precede the upgrade card. Trust checks expand for details. An
unavailable account status cannot imply that a photo is missing. Sent and
Received share a pressable profile row. Profile Details reserves space for
translated actions and confirms an interest inline. The note choices scroll
above the two send buttons. Only the four approved wire values can be sent.

Run `test/profile_surfaces_test.dart` for small-screen and accessibility
checks. For a physical staging phone, `tool/build_india_pilot.ps1 -ProfileSurfaceTest`
builds a self-running test APK with fictional accounts and in-memory interest
writes. It uses the staging package. Check for 30 unique
`SILARAH_SURFACES_OK` entries and the final test result. The OnePlus passed
all three themes in all ten languages on 29 December. Rebuild without the
switch and reinstall the regular staging APK with `adb install -r` afterward.

**India 1.2.4 (51600).** The owner approved release. Migration 383 is
installed on staging and production. Both versions of the call history RPC
were verified. It adds `get_my_call_log_v2` and keeps the original RPC for
installed versions. Read the status of the original match even after a rematch.
Closed matches keep history and reporting without contact actions. An
unconfirmed ring can mean an offline phone. Never infer a rejection or
publish a member's presence. The staging call suites passed 330 assertions.
Use `supabase/tests/call_blocked_member_test.sql` for the new checks.

The Sent and Received cards share a profile link and offer Open Chat on a
current match through the usual conversation access checks. On a OnePlus,
fictional profiles exercised both routes from Sent, one Back to return,
closed and active call details and a simulated Play update. The standard
staging app was restored afterward. No member calls or messages were sent.

The first Play update prompt shipped in 51500. The next build checks again
on resume, retries unknown responses and shows a confirmed offer across
the main tabs. Only an explicit dismissal snoozes that version. A real
upgrade still needs an eligible Play account and a newer Play build.
The Android 15 and 16 display checks in section 5 predate these changes.

**India 1.2.3 (51500) rollout.** Based on 1.2.2 (51400) with
both Discover fixes. The new day pass costs ₹15 for 24 hours with no
automatic renewal or included call minutes. The ₹19 pack adds 20 minutes
and does not activate Premium. Migration 381 aligns the reference price.
Two ₹15 Google license purchases passed buyer verification in the isolated
QA build. Production now has migrations 374 through 381, the buyer check
and refund worker. The owner approved the India rollout. Verify the default
offering and Play review state before announcing availability. See the
[billing test record](india_day_pass.md) and [release notes](../release/play-store/whats-new-51500.txt).
Simulated update checks passed on Android. A real in-app update needs a
later Play build. Version 2.8.3 disclosures are dated 23 December 2026.

The admin panel supports adding a second authenticator while
signed in with a verified factor. Verify the backup on a separate device
before removing the original. If no factor is available, use the existing
staff recovery procedure. Password-only replacement remains disabled.

**India 1.2.0 (51200).** Owner approved the India rollout. Check Play
Console for review and availability before describing the update as live.
This supersedes earlier pilot holds. The matching backend is
`373_india_member_tools.sql`. Staging already contains its definitions.
Verify all 34 routines, both scheduled jobs and the recorded migration.
Never replay the staging fixture scripts in production.

Discovery has no daily profile cap. Preserve the separate interest and
messaging rules. The update adds saved search alerts, revisiting and hiding
profiles, guided bios, family PDFs, mutual Before Nikah answers and limited
introductions. Chat has on-device drafts, a 15-minute edit window and a
single route when opened from Discovery. Staff access to reported edits
requires MFA and an audit entry. See [release checks](india_member_pilot.md)
for eligibility, language, device, billing and privacy results. The public
site and Play copy identify the app version while rollout is pending.

### Earlier releases

**Android 1.1.9 (51100) chat keyboard fix.** Client only. The newest
message stays above the composer as the keyboard opens and a draft grows.
The timeline still reads oldest to newest. Scroll offset zero now means
the newest end, and older pages load at the opposite end. Keep the reader
in place when loading history. Run `test/chat_typing_presence_test.dart`
and check a multi-line draft and a scrolled-back chat on a physical device.
Verify India review and availability in Play Console separately.

**Android 1.1.8 (51000) photo session recovery.** This is a client-only
update. Check Play Console separately for review and availability in India.
On 16 December the Play app reported a photo signing 401 while Auth reported
a missing session. The photo limiter recorded zero rejections. A new login
restored both signing and downloads.

All three photo read paths refresh a rejected login once, sharing an
in-flight refresh. A successful refresh allows one replay. A revoked login
returns to sign-in and clears photo state. Privacy refusals, rate limits,
and network errors do not trigger this replay. Upload and delete calls
are unchanged. Run `test/photo_session_recovery_test.dart` and
`test/photo_request_resilience_test.dart`. Test actual revocation only
on a disposable staging session. Never invalidate a member's session.

**India safety rollout, Android 1.1.7 (50900).** Production has migrations
367–372 and the updated staff-alert-email worker. No expansion
migrations were added. The admin watch and policy 2.8.2 are live. Migration 372
restores inbox reads on fresh databases and leaves existing hosted permissions
unchanged. Verify Play availability separately from submission.

**Migration 370 is already installed on staging and production.** It accepts
the four fixed English wire values or no note. New clients translate them
when displayed. Older clients can send no note but their custom notes will
be rejected. Never silently discard a member's typed text. Existing historical
rows remain intact. Do not reapply 370.

Migration 371 adds a five-minute urgent review clock. Read
[the trial and handoff](india_urgent_reports.md) for the moderation procedure,
delivery checks and open legal questions. Staging's isolated mail trial is separate from the normal staff
queue. An MFA moderator exercised the full mailbox review on staging. The
locked OnePlus received the separate staging push. Gmail notification display
was not confirmed. The staging window closes at 00:00 IST on 16 March 2027.
Never run the trial scripts or deploy the staging pager to production.

**Capacity and Discovery are live.** Migration 365 is installed on staging
and production. No app changes. The installed SQL, twelve function
definitions and their role permissions matched across environments. All
production preference scores, Discovery eligibility, profile visibility
and city assignments matched before and after rollout.

For fresh database builds, the copy of 365 in Git also recognizes the
multiline statements from migration 283. Both hosted projects used the
same compact form. Keep their existing migration history. Do not reapply 365.

The daily cleanup now keeps 72 hours of successful runs for jobs
with at least 12 recent successes. Failures and infrequent jobs keep the
14-day policy. The private worker ledger stays at 30 days. Postgres can
reuse deleted space without reducing the disk allocation immediately.

Discovery evaluates the same thirteen criteria in one pass. It applies
the cursor before the daily view window and removes ordinality during
aggregation. In staging, 676 directional scores and four sets of page
results matched before and after. The migration adds nine foreign-key
indexes and a surrogate key for municipal polygons. A separate staging
maintenance run rebuilt four oversized indexes after synthetic load tests.
Keep indexes needed for private photo reviews, moderation and geography
even if recent traffic is too low to show scans.

**Staff mail on staging.** The guarded script `tool/staging_staff_alert_inbox.sql`
was applied separately on staging to prevent calls to the missing provider.
Staff inbox alerts remain live. Held email copies have `sandboxed_at` set,
remain unsent, expire under the existing 30-day policy and cannot be claimed
or replayed. Member emails are unaffected. For a future approved staging
mail test, first configure a test-only provider and safe recipients, then
drop the default on `private.staff_alert_emails.sandboxed_at` for new mail.
Production has the normal NULL default and the retry job is active.
Never run the staging script or the staging index rebuild on production.

Run `supabase/tests/capacity_optimization_test.sql`, the Discovery and
staff alert rollback suites and the full database test suite before rollout.
Run `python tool/benchmark_staging_discovery.py` for a synthetic comparison.
The authenticated Flutter location test passed 72 selections and coordinate
checks across all 36 states and union territories on staging. Three extra
signed selections passed without cached city IDs. For a rerun, use a
disposable staging session for `test/live_staging/india_location_staging_test.dart`.
Verify deletion by the fixture's exact Auth ID and confirm its sessions and
app row are gone. Keep synthetic sign-in domains out of the member email field.

**Signup reminders and legacy pause invitations are live.** Migration 364
is installed on staging and production. No Android code changed. The
existing daily job runs at 11:45 am IST and uses the activity
reminder preference, quiet hours and a shared 72-hour cooldown. A registered
device is required for signup reminders. Unfinished signups can receive
at most two, after 24 and 120 hours away. A late first run skips earlier
milestones, and the window ends after 14 days away.

The migration captures old automatic pauses only where the profile write
matches both the timestamp and transaction of a completed old job. Run
history expires. If proof is absent, skip the invitation. Never infer
consent from a date or reset visibility. A new pause cancels the invitation.
The member chooses **Resume profile**. Both notifications use the Profile
link already in 50700. The app redirects unfinished signups to their saved step.

Run the rollback tests in `supabase/tests/signup_and_legacy_resume_reminders_test.sql`,
`inactivity_reminders_test.sql` and `inactivity_discovery_test.sql`. The
app routing test is `test/signup_reminder_navigation_test.dart`. Staging
also records versions 267–272 that are absent from this checkout. For the
staging deployment, fetch its history into an isolated temporary working
directory and dry-run only the new migration. Production records migrations
346 and 347 under timestamp versions. Their SQL matched the numbered files
at rollout. Match the remote filenames in an isolated copy for future
deployments. Keep the live migration history intact.

**Production backend updated and Android 1.1.5+50700 published on 13 December.**
Migrations 362 and 363 are installed on both environments. The production
functions match staging, the automatic pause job is gone and the daily
reminder job is present. With owner approval, the signed bundle was sent
to Google Play at 3:13 pm IST for the India production track (100%).
The submission included English, Hindi and Urdu listings and release
notes, eight phone screenshots and the artwork declaration. Play Console
confirmed the production release and store listing as **Published**.
The annotated tag `release-50700` identifies the uploaded build.
The signed bundle is stored outside Git.

Migration 363 follows 362. It
allows the same Discovery filters for both plans, including distance,
photo verification, guardian connection, mother tongue, community and
post-marriage living. The app offers up to three saved searches per
account on this device. No subscription, interest, call or daily view
limits changed. Across India is the default.

The new activity windows are 7, 14 and 30 days. New profiles use 7 or
30 days from profile creation. Restored legacy recent searches use 14
days. Marriage timeline and relocation use the answers from Edit Profile.
Run `supabase/tests/inactivity_discovery_test.sql` against installed 363.
The notification inventory accepts both new windows.

The English, Hindi and Urdu home pages use the garden artwork, a
script-free app tour and membership comparison. The site describes free
filters and saved searches from Android 1.1.5 onwards. Version 1.1.4
can still show Premium locks. Store assets are in `release/play-store`.
The OnePlus updated from 50600 to 50700 through Google Play. Installation
is confirmed. Verify free filters, saved searches, Premium cards, manual
pause and reminder navigation separately on the Play build.

In the staff panel, open **Moderation → Discovery eligibility** or
**Check Discovery** on a member review. Eligibility describes the
profile before viewer filters, blocks and daily limits. **System health**
shows the reminder schedule and flags a reactivated automatic pause job.
Run `npm run test:discovery` in `admin/` to check these diagnostics.

**Production activity changes.** Migration 362 retires the 30-day
automatic pause without changing existing visibility. Discovery gives recent
activity up to eight points and requires an approved, active main photo for
both sides, including private photos. Manual pause still applies. The existing
daily reminder job checks days 3, 7, 14 (incomplete profiles with gaps), 30,
60 and every 30 days thereafter. It honors quiet hours and the activity
notification setting. Recheck with the rollback suites
`supabase/tests/inactivity_discovery_test.sql` and
`supabase/tests/inactivity_reminders_test.sql`.

On the OnePlus staging build, pausing cleared cached cards and resuming
reloaded them with the chosen city and daily quota intact. The day-3 test
push opened Discover and marked the reminder read. Reopening the same
reminder from either inbox also returned to Discover. Later milestones
were tested with simulated inactivity on staging. Use
`test/discovery_pause_resume_test.dart` and
`test/notification_reminder_navigation_test.dart` for regressions.
The 50700 bundle includes these client fixes, the ten localized
Settings captions and the incoming-call timer cleanup. The installed
staging APK is for testing only.

Across India discovery and free state, city and village filters passed staging
on the OnePlus with male and female accounts. The owner approved the India launch on 12 December. Migrations 360 and 361 are live. Follow the [India discovery release handoff](../release/india-discovery-2026-12-11.md)
for the Android release, phone verification and website timing.

- The Android app is publicly available on Google Play in India. The website
  links directly to the listing using official English, Hindi and Urdu badges.
  Refund retries and proceeds estimates have been tested on staging.
  The pricing page advises browsing nearby profiles before buying Premium.
- Launch market: **India only, Android only**. Global/US/Canada work is parked
  on the `expansion/us-canada` branch and must not be merged before the India
  launch is stable.
- Store listing (en-US, hi-IN, ur) with voice calls was sent for Google review
  on 29 November. Assets and copy: `release/play-store/`.
- Pricing (India): Premium ₹299/month or ₹749/3 months, 30 call minutes every
  30 days; minute packs 20/60/150/350 minutes for ₹19/49/99/199.

After production approval (in this order): revert the closed-test countries to
India only and remove tester accounts, revisit the Play trader declaration,
then the admin-panel improvements (free-plan limits card, email alerts).

## 3. Branches and releases

- **`main` is the only working line.** Branch from `main`, merge back into
  `main`, push. Do not keep long-lived release branches.
- Releases are **tags**: `release-<versionCode>` (for example `release-50300`),
  annotated, on the commit that was uploaded to Play.
- `expansion/us-canada` is the only parked branch.
- Commit messages end with the co-author line the session provides. Commit by
  path; never commit `config/*.json` (real config), `.env*`, keystores or
  `release/device-qa-*` screenshots.
- Session worktrees live under `.claude/worktrees/`; remove them (and their
  branches) once their work is merged.

## 4. Environments

| | Supabase project ref | Notes |
|---|---|---|
| Staging | `ykmgkrveucslglxvcyss` | all changes land here first |
| Production | `jukpscfxzwttgtxvrbmj` | only after staging is verified and the owner agrees |

- Migrations are numbered in `supabase/migrations/`; apply to staging, verify,
  then production. Deploy functions with
  `supabase functions deploy <name> --remote=<ref> --yes`.
- The sign-up hook (`hook_before_user_created`) requires consent bound to the
  address before an account can exist (migrations 315–317). The Auth admin API
  bypasses it; public `/otp` sign-ups must bind consent first.
- Prefer the MCP servers (Supabase, dart, firebase/Crashlytics) over CLI or
  browser work when they can do the job.

## 5. Building and shipping the Android app

Use **Flutter 3.44.9**, the version pinned in CI. Flutter's Android embedding
in this version guards legacy bar colour setters on Android 15+. The Gradle
wrapper uses Gradle 9.1.0 with AGP 9.0.1. Keep the Kotlin plugin and legacy
DSL compatibility settings until all Android plugins support the new DSL
and built-in Kotlin. The release script and CI read the actual R8 report in
the generated bundle with `tool/verify_android_optimization.py`.

For the physical display tests, use `tool/build_india_pilot.ps1 -BuildRingTest`.
Install the arm64 staging APK and the debug Android test APK on the same
phone. With notifications allowed for Silarah Staging, run
`adb shell am instrument -w -e class com.silarah.app.IncomingCallInsetsTest com.silarah.app.staging.test/androidx.test.runner.AndroidJUnitRunner`.
This check requires the staging package. It uses a local notification and
fictional caller data. Verify on an Android 15+ phone as well as an older
device before claiming coverage of Android 15's enforced edge-to-edge mode.

On a **fresh, English-language staging install** on Android 15 or later,
run the same command without `-e class com.silarah.app.IncomingCallInsetsTest`
to include `FirstLaunchInsetsTest`. It checks the heading and Continue button
against the system bars and cutout without progressing through signup.
Do not clear an existing user's data to run this check. Both ring tests and
the first-launch test passed on a Pixel 9 (Android 15) and Pixel 10 (Android
16) in Firebase Test Lab. The ring tests also passed on Android 13.

1. Bump `version:` in `pubspec.yaml` (`x.y.z+versionCode`).
2. Run the checks: `flutter analyze`, `flutter test`, `python tool/secret_scan.py`.
3. Build with `tool/build_android_release.ps1` (reads the ignored
   `config/prod.local.json`). **Never** add `SILARAH_PERF_LOG` to a release
   build; it is only for measurement APKs.
4. Phone test APKs must use `--split-per-abi` (arm64 versionCode = base + 2000).
5. With owner approval, upload the AAB to the agreed Play track. Production
   is India only. Managed publishing is off, so an approved review goes
   live automatically.
6. Tag the commit `release-<versionCode>` and push the tag.

Device testing: use the physical OnePlus test phone over adb. **No Android
emulator** (it freezes the laptop). Check which app is in front before every
adb tap. Never toggle mobile data or airplane mode on the phone (it tethers
the PC).

## 6. Play Store listing and screenshots

- Copy: `release/play-store/listing-en-US.md`, `listing-hi-IN.md`,
  `listing-ur.md` (no rankings such as "#1/best", no claims the app cannot
  back). Compliance test: `test/play_compliance_truthfulness_test.dart`.
- Screenshots: phone captures in `release/play-store/screenshots/raw/`, framed
  by `screenshots/frame.html` and `render_screenshots.sh` into `phone-1..8.png`.
  Feature graphic: `feature-graphic.html` → `render_feature_graphic.sh`.
- **Store graphics never show real members.** Use the fictional demo cast on
  staging with illustrated portraits. Screens and graphics are declared as
  AI-assisted in Play Console's AI asset labelling; the app icon is not.
- Hindi and Urdu listings inherit the default (English) graphics.

## 7. Website (silarah.com and app.silarah.com)

- `site/` → Cloudflare Pages project `silarah`; `site-app/` → project
  `silarah-app`. Deploy:
  `wrangler pages deploy site --project-name silarah --branch main --commit-hash <sha>`
  (and `site-app` / `silarah-app`).
- **Edit the HTML in `site/` directly.** `tool/build_city_pages.py` and
  `tool/build_site_languages.py` are historical; rerunning them overwrites SEO
  work.
- Bump the stylesheet query (`styles.css?v=YYYYMMDD`) on every page when
  `styles.css` changes.
- The static pages link directly to Google Play. Their download badges come
  from Google's official localized web badge assets. `site/_worker.js`
  adds an outside-India note and language offer at the edge. The home
  pages use a versioned garden stylesheet in site/assets. `site-app/_worker.js` handles existing app.silarah.com links.
- SEO / AEO / GEO: every indexable page has a title (≈50–60 chars), a
  description (≈120–160), canonical, Open Graph/Twitter tags and JSON-LD;
  `sitemap.xml` lists every page; `llms.txt` holds verified facts for AI
  assistants; `robots.txt` allows search and AI crawlers; `404.html` returns a
  real 404. Keep `llms.txt` and the home JSON-LD in step with prices and
  features.
- After each deploy: `node tool/indexnow_submit.mjs` (Bing and others) and,
  for big changes, resubmit the sitemap in Google Search Console.
- Website tests: `test/public_site_launch_readiness_test.dart`,
  `test/public_app_link_wiring_test.dart`, `test/play_compliance_truthfulness_test.dart`.
- Never claim member counts, success stories or rankings.

## 8. Legal

- Policy text lives in `lib/core/legal/legal_documents.dart` (version and
  effective date) with translations in `legal_translations.dart`, mirrored on
  `site/*/index.html`. Version 2.8.3 is effective 23 December 2026.
  Migration 379 preserves earlier consent receipts.
- A policy change needs: draft for the owner's approval, version bump, a
  migration that records the new consent version, the site pages, and the
  legal tests.
- Silarah refunds only its own mistakes (double charge, wrong amount, fault on
  our side) and unauthorised charges. Legal text must be exact and checked
  against Indian law (DPDP Act, IT Rules, Consumer Protection).

## 9. Owner's working rules

1. Staging first; ask before any production change.
2. Root-cause fixes only; no workarounds that hide a problem.
3. When unsure how something should behave, copy the proven pattern of
   WhatsApp, Telegram or Instagram and say which one.
4. Never enter passwords or one-time codes; the owner types sign-in codes.
5. Never print or commit secrets.
6. Photos publish instantly and are reviewed after (owner's choice); don't
   re-report this as a bug.
7. Photo attestation (`PHOTO_ATTESTATION_REQUIRED`) stays off until a
   Play-delivered build logs valid App Check tokens.
8. Keep everything simple for the owner: plain language, decisions summarised,
   one question at a time.

## 10. Where to find things

| Need | Look in |
|---|---|
| App code | `lib/` (features under `lib/features/`, shared under `lib/core/`) |
| Tests | `test/` (Flutter suite), `test/live_staging/` (authenticated staging checks) |
| Database | `supabase/migrations/`, `supabase/functions/`, `supabase/tests/` |
| Admin panel | `admin/` |
| Release material | `release/` (listing, data safety, reviewer notes, checklists) |
| Design system | [DESIGN.md](../DESIGN.md) |
| Audits and plans | `docs/` (security audit, final audit, launch readiness, backlog) |
