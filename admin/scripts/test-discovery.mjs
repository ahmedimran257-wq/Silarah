import assert from "node:assert/strict";
import { directoryStatus, discoveryStatus, reminderHealth } from "../src/lib/discovery.ts";

const profile = (eligible, ...reasons) => discoveryStatus({ eligible, exclusion_reasons: reasons });
assert.equal(profile(true).label, "Eligible");
assert.equal(profile(false).status, "pending");
assert.equal(profile(true, "profile_hidden").status, "pending");
const hidden = profile(false, "profile_paused", "approved_primary_photo_missing");
assert.equal(hidden.status, "hidden");
assert.match(hidden.message, /Profile paused/);
assert.doesNotMatch(hidden.message, /resume/);
assert.match(profile(false, "profile_paused").message, /resume in Settings/);
for (const blocker of ["account_deleted", "account_banned", "account_shadowbanned", "onboarding_incomplete"]) {
  assert.doesNotMatch(profile(false, "profile_paused", blocker).message, /resume/);
}
assert.equal(profile(false, "profile_paused", "account_deleted").status, "deleted");
assert.match(hidden.message, /approved main photo/);
assert.match(profile(false, "account_shadowbanned").message, /moderation/);
assert.equal(profile(false, "new_reason").message, "new reason");
assert.equal(profile(false, "constructor").message, "constructor");
console.log("PASS: eligibility, conflicting results, manual pause, main photo and unknown reasons.");

const reminder = { name: "process_member_reminders_daily", active: true, last_status: "succeeded", failures_24h: 0 };
const oldPause = { name: "hide_inactive_profiles_daily", active: true };
const check = (...jobs) => reminderHealth({ jobs });
assert.equal(reminderHealth(null).label, "Unavailable");
assert.match(check().detail, /missing/);
assert.match(check({ ...reminder, active: false }).detail, /disabled/);
assert.equal(check({ ...reminder, last_status: "failed" }).warning, true);
assert.equal(check({ ...reminder, failures_24h: 1 }).warning, true);
assert.match(check(reminder, oldPause).detail, /automatic pause/);
assert.equal(check(reminder, { ...oldPause, active: false }).warning, false);
assert.equal(check(reminder).label, "Scheduled");
console.log("PASS: unavailable, missing, disabled or failed reminders and the retired pause job.");

assert.equal(profile(false, "account_deleted", "profile_paused").label, "Deletion requested");
assert.equal(profile(false, "onboarding_incomplete", "profile_paused").label, "Incomplete signup");
assert.doesNotMatch(profile(false, "onboarding_incomplete", "profile_paused").message, /paused/i);
assert.equal(profile(false, "profile_suspended", "onboarding_incomplete").status, "hidden");
assert.equal(profile(false, "approved_primary_photo_missing").label, "Main photo required");
assert.equal(directoryStatus("signup_started").label, "Signup started");
assert.equal(directoryStatus("pending_deletion").label, "Deletion requested");
assert.equal(directoryStatus("paused").status, "paused");
assert.equal(directoryStatus("incomplete").label, "Incomplete signup");
console.log("PASS: pre-profile signups, incomplete accounts, missing photos, suspensions, pauses and deletions.");
