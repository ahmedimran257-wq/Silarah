# Legal review of policy 2.6.0 (United States and Canada)

Review date: 24 October 2026 · Branch: `expansion/us-canada`

This is an engineering-side legal review of the drafted documents against the
statutes they rely on. It is not legal advice and is not a substitute for a
lawyer licensed in each jurisdiction, who should sign off before the
countries are enabled.

## Corrections made

| # | Issue found | Law | Correction |
|---|---|---|---|
| 1 | Device location was stored to 3 decimals (~110 m), which is "precise geolocation" (within 1,750 ft) — sensitive data needing opt-in consent | CCPA/CPRA; VA, CO, CT, TX, OR and other state privacy laws | Location is snapped to a 0.02° grid (~2 km) on the phone and on the server (migration 272), existing points re-snapped; policy now says precise geolocation is not collected |
| 2 | Cancellation window was "within three business days" without the statutory deadline, refund timing or written-notice method | Cal. Civ. Code §1694.1 and similar dating-service statutes (NY GBL §394-c, 815 ILCS 615, etc.) | Now "before midnight of the third business day", written notice by email or mail, refund within 10 days; death and disability wording follows the statutes |
| 3 | DMCA counter-notice elements and restoration timing missing | 17 U.S.C. §512(c)(3), §512(g) | Full notice and counter-notice elements and the 10–14 business-day restoration rule added |
| 4 | TAKE IT DOWN request elements not stated in the Terms | TAKE IT DOWN Act (2025) | Valid-request elements, 48-hour removal and known-copy removal stated |
| 5 | "Opt out of significant profiling" was not the statutory concept; no 12-month disclosure statement | CCPA §1798.110/.115/.130; VA/CO/CT definitions | Uses "profiling in furtherance of decisions that produce legal or similarly significant effects"; states categories disclosed and none sold or shared in 12 months; adds third-party list right (OR, MN) and agent verification |
| 6 | Photo-check notice not framed as a public biometric policy | Colorado HB24-1130 (in force July 2025); BIPA-style requirements | Section 12 is now declared the public biometric data policy with retention schedule, destruction guidelines and incident notice |
| 7 | Quebec distance-contract disclosures and copy-of-contract obligation missing; liability exclusions not carved out | Quebec CPA ss. 10, 54.4, 54.5, 54.8 | Disclosure list, 15-day contract copy, cancellation right and carve-out of Terms §§11–12 added |
| 8 | Governing law clause did not give Quebec consumers their forum and mandatory law | Civil Code of Québec arts. 3117, 3149; CPA s. 11.1 | Consumers keep mandatory local law and may sue where they live; Quebec courts expressly available |
| 9 | Behaviour-based ranking described but left on by default for Quebec | Quebec private-sector Act s. 8.1 (Law 25) — profiling functions off by default | Policy now commits to "Personalised ranking" off by default for Quebec members (**engineering not yet built — see blocker A**) |
| 10 | French version only appeared when the app was in French | Charter of the French language s. 55 (Bill 96) | Canadian devices open Terms and Privacy in French first at signup, with a bilingual express-choice notice |
| 11 | Background-screening disclosure only shown before first chat | NJ Internet Dating Safety Act; Texas Bus. & Com. Code ch. 106; Illinois Internet Dating Safety Act | Disclosure added to the signup screen and the homepage footer, in addition to chat and Terms |
| 12 | CASL consent request did not identify the sender or the right to withdraw; unsubscribe timing missing | CASL s. 10; CRTC regulations | Toggle text names Silarah and its contact and says consent can be withdrawn; Terms commit to identification, contact details and unsubscribe within 10 business days |

## Blockers before enabling US or Canada

A. **Personalised ranking (Quebec).** Build the setting the Privacy Policy now
   promises: for Quebec members, ranking that uses their activity is off until
   they opt in; while off, their feed is ordered by stated preferences and
   recency, and their own score is not computed or used. Do not open Quebec
   until this ships.

B. **Postal address.** The Terms and Refund Policy direct cancellation notices
   to "the postal address shown in the Legal Center". Dating-service statutes
   and the Quebec CPA require a physical address. Publish one in the Legal
   Center and the purchase disclosures.

C. **DMCA designated agent.** Register an agent with the US Copyright Office
   (online, small fee) and publish the agent's name, address, phone and email.
   Safe-harbour protection depends on it; the text does not claim it.

D. **Quebec privacy officer.** Formally designate the person in charge of the
   protection of personal information (by default, the highest-ranking
   officer) by written delegation. The policy publishes the title and contact,
   which is what the Act requires to be public.

E. **Privacy impact assessment.** Complete and keep on file the written
   assessment for transferring Quebec data to Tokyo and to the processors in
   Privacy §7.

F. **Counsel confirmations.** State list for dating-service rights and safety
   laws; whether to keep Indian governing law; Washington My Health My Data and
   Nevada consumer-health laws (lifestyle fields such as smoking habits may be
   argued to be health data); and a professional legal translation of the
   French documents.

G. **Effective date.** Set `LegalDocuments.effectiveDate` and the site pages to
   the real publication date.
