# United States and Canada expansion plan

Branch: `expansion/us-canada` (cut from `release/42045`). India ships first on
`release/42045`; this is the following release. US and Canada stay disabled in
`public.launch_countries` until every gate below is closed.

This plan is engineering's map of the work, not legal advice. Every legal item
needs sign-off from counsel licensed in the relevant jurisdiction before the
countries are enabled. See `docs/global_launch_readiness.md` for the general
expansion blockers this plan builds on.

## Owner decisions (2026-10-24)

| Topic | Decision |
|---|---|
| Timing | India first; US/Canada as the next release |
| Photo trust check | Unavailable to members located in Illinois, Texas and Washington; elsewhere behind a written biometric consent and published retention schedule |
| Quebec | Included with full Law 25 and French-language compliance |
| Demand | Owner to confirm human US/Canada traffic in Cloudflare before build starts |

## Gate 0: confirm demand

Cloudflare's country totals include crawlers, which are mostly US-hosted.
Before building, confirm human visits:

- Analytics & Logs → Traffic: compare unique visitors with requests per country
  and check the top paths and user agents for crawler patterns.
- Security → Analytics (or Bots): exclude automated and verified-bot traffic.
- Optional: enable Cloudflare Web Analytics (visitor beacon). The site CSP
  (`site/_headers`, `script-src 'self'`) must allow the beacon host first.

## Gate 1: product and data changes

Already in place: 198-country catalogue with currency and pricing tier, live
US/CA city lookup, server-driven `launch_countries` with an app global mode,
French UI locale, per-user `users.timezone`.

| Area | Work | Where |
|---|---|---|
| Launch catalogue | Seed `US`, `CA` disabled; flip `enabled` only at launch | new migration, `launch_countries` |
| Regions | Use states/provinces from the live city provider; verify region names resolve for all 50 states + DC and 13 provinces/territories | `cities`/`regions`, `city_search_field.dart` |
| Discovery scope | Replace India-only copy ("View all India") with country-aware copy; decide whether US↔Canada cross-border matching is allowed | `discovery_filter_sheet.dart`, `discovery_filter.dart`, `ui_copy.dart`, discovery RPCs |
| Notification time | Replace the India default timezone with the device timezone captured at onboarding and on resume | migrations 220/222/249 defaults, onboarding |
| Pricing | Add US/CA pricing tiers; create USD/CAD prices for `silarah_monthly` and `silarah_three_month`; attach in RevenueCat | `countries.pricing_tier`, Play Console, RevenueCat |
| Community data | Review sects/communities/languages lists for North American members | `country_sects_data.dart`, `country_communities_data.dart`, `country_languages_data.dart` |
| Photo trust check | Hide and server-reject verification for members whose profile region is IL, TX or WA; add a biometric consent step and retention notice for everyone else in the US | `badge_verification_screen.dart`, `photo-verification` function, verification RPCs |
| Quebec defaults | Location-based matching and profile-view tracking off by default for Quebec members until they opt in | onboarding, discovery preferences |
| Marketing messages | Canadian members: reminders/nudges that promote the service need express opt-in (CASL); transactional notices stay | `process_member_reminders`, profile nudges, notification prefs |
| Take It Down process | In-app and web form for reporting non-consensual intimate images; removal within 48 hours of a valid request, with audit trail | reports, moderation queue, admin panel, `site/` |
| Safety disclosure | Show the dating-safety awareness notice and "Silarah does not conduct criminal background checks" before first messaging | onboarding/chat entry, legal copy |

### Gate 1 status (2026-10-24)

Built on `expansion/us-canada`, migrations 267–270 applied to **staging only**:

| Item | Status |
|---|---|
| Launch catalogue | Already present: `US`/`CA` rows exist disabled; both on `tier_1` pricing |
| Notification time | Done — device IANA zone sent for non-India members; migration 267 validates zones |
| Discovery scope and copy | Done — home-market scope and state/city search for IN/US/CA, translated |
| Photo trust check | Done for IL/TX/WA (migration 268, app stops before the camera). The consent screen for other US states waits for counsel-approved wording (Gate 2) |
| Quebec defaults | Done — request-only photo privacy preselected. Device location already opt-in (radius filter + OS prompt) |
| Marketing messages | Done — "Offers and announcements" setting; Canadians opted out until they choose; staff campaigns gated (migration 269) |
| Safety disclosure | Done — one-time notice before first chat; Safety Center updated (site not yet deployed) |
| Take It Down | Done — `intimate_image` report reason with 48-hour deadline and queue priority (migration 270); email route on Safety Center |
| Regions | Open — verify all 50 states + DC and 13 provinces resolve through the live city provider on staging |
| Cross-border matching | Open — product decision: should US↔Canada (and India↔North America) discovery be allowed? Global mode currently allows it |
| Community data | Open — review sects/communities/languages for North America |
| Quebec profiling | Open for counsel — Law 25 may treat behavioural ranking (Glicko/ranking scores) as profiling that must be off by default |
| Pricing | Open (owner) — create USD/CAD prices in Play Console and attach in RevenueCat |
| Deployments | Open — apply 267–270 to production, deploy `photo-verification` function and the site, only when the release ships |

## Gate 2: legal documents and consents

Publish as policy version `2.6.0` using the backend-first consent rollout
pattern from migration 264 (old clients keep working; no relabelled evidence).

United States:

- Privacy policy US section: categories collected, purposes, retention,
  processors, the religious-data consent (sensitive data under CA, CO, CT, VA,
  TX and other state laws), state privacy-rights request method and appeal,
  no sale/sharing for cross-context advertising, and the biometric retention
  and destruction schedule for the photo trust check.
- Terms: state-specific subscriber rights commonly required for dating-service
  contracts (cancellation within 3 business days, refund on death or
  disability, relocation) for states such as CA, NY, IL, OH, WI, MN, IA, AZ,
  CT, NC and RI — counsel to confirm the exact list and wording.
- Online dating safety laws (NJ, NY, IL, TX, MI — counsel to confirm list):
  safety awareness notification and background-check disclosure.
- Auto-renewal disclosures before purchase (renewal terms, price, how to
  cancel) next to the Play purchase button.
- DMCA: register a designated agent with the US Copyright Office and publish
  the notice-and-takedown process.
- Take It Down Act: publish the NCII removal process.

Canada:

- PIPEDA-aligned privacy section: purposes, consent, access/correction,
  safeguards, breach records, cross-border processing (database hosted in
  Tokyo, `ap-northeast-1`).
- Quebec Law 25: publish the person in charge of personal information and
  their contact, privacy-protective defaults, consent for sensitive data,
  a privacy impact assessment for transfers outside Quebec, and incident
  register.
- French: French versions of Terms, Privacy Policy and purchase terms, offered
  to Quebec members before they accept (Charter of the French Language).
- CASL consent wording for promotional email and push.

### Gate 2 status (2026-10-24)

Drafted on `expansion/us-canada` as policy **2.6.0** (effective date to be
set on release). Migration 271 applied to **staging only**.

| Item | Status |
|---|---|
| Terms §13 United States | Drafted — auto-renewal, 3-business-day cancellation and death/disability/relocation refunds, background-check disclosure, copyright notice and counter-notice, intimate-image removal, small-claims and no arbitration |
| Terms §14 Canada | Drafted — provincial consumer law, Quebec French-first acceptance, Quebec CPA, CASL |
| Privacy §12 biometric | Drafted — on-device estimates never leave the phone (verified in code), written consent, 48-hour deletion, no sale, IL/TX/WA excluded |
| Privacy §13 US state rights | Drafted — categories, sensitive data, no sale/sharing, rights, 45-day response, agents, appeals |
| Privacy §14 Canada/Quebec | Drafted — PIPEDA/Law 25, privacy officer, transfers, defaults, ranking disclosure, de-indexing, incident reporting, complaints |
| Refund §7 | Drafted |
| Consent rollout | Done — 2.6.0 accepted backend-first; 2.4.0/2.5.0 clients unaffected |
| Photo-check consent | Done — recorded `photo_check_biometric` consent, required by the server for US members |
| French | Done — Terms, Privacy, Refund in app (switchable) and at `/fr/…`, parity-tested |

Needs counsel before enabling the countries:

- Confirm the state lists for dating-service rights and safety laws, and the
  exact cancellation and refund wording.
- Decide whether to keep Indian governing law for US/Canadian consumers and
  confirm the no-arbitration position.
- DMCA: register a designated agent with the US Copyright Office and publish
  a postal address; the text does not claim registration.
- Name the Quebec person in charge of personal information (default is the
  highest-ranking officer) and complete the written privacy impact assessment
  for the Tokyo hosting.
- Confirm whether discovery ranking is "profiling" under Law 25 and needs an
  off-by-default switch for Quebec.
- Decide whether Quebec members must see French first at the signup legal
  gate (today: French when the app language is French, and a switch on
  every contract document).
- Have a professional legal translator review the French documents.

## Gate 3: store and operations

- Play Console: add US and Canada to country availability, update Data safety
  and content rating answers, reviewer instructions for the new markets.
- Firebase/App Check: unchanged by market, but the Play app-signing SHA must
  already be registered (India blocker).
- Support: US/Canada support hours and an address for legal notices.
- Device QA: run `release/device-qa.md` with a US and a Canadian test account,
  including an Illinois-located account (verification must be unavailable) and
  a Quebec account (French legal text, opt-in defaults).

## Launch switch

1. All gates closed and counsel sign-off recorded here.
2. Ship the app build containing the changes.
3. Enable `US` and `CA` in `launch_countries` on staging, run QA, then production.
4. Add the countries in Play Console availability last.
