import type { DiscoveryEligibilityRow, ScheduledJobs } from "./operations";

const reasonLabels: Record<string, string> = {
  profile_hidden: "Profile hidden.",
  profile_paused: "Profile paused.",
  profile_suspended: "Profile suspended.",
  onboarding_incomplete: "Signup is incomplete.",
  profile_not_approved: "Profile has no approval yet.",
  account_banned: "Account banned.",
  account_shadowbanned: "Account restricted by moderation.",
  approved_primary_photo_missing: "An active, approved main photo is missing. Other approved photos cannot replace it.",
};

// The server checks profile eligibility. It cannot predict any particular
// viewer’s feed, which also depends on safety checks, filters and viewing history.
export function discoveryStatus(profile: Pick<DiscoveryEligibilityRow, "eligible" | "exclusion_reasons">) {
  const reasons = profile.exclusion_reasons;
  if (profile.eligible && reasons.length === 0) {
    return { label: "Eligible", status: "visible", message: "Passed the profile checks." };
  }
  if (profile.eligible || reasons.length === 0) {
    return { label: "Check profile", status: "pending", message: "Eligibility could not be confirmed. Review this member’s account." };
  }
  // Deletion also sets visibility to paused. Only suggest Settings when
  // the pause is the sole reason the server gives for exclusion.
  if (reasons.includes("account_deleted")) {
    return { label: "Deletion requested", status: "deleted", message: "This account is excluded from Discovery during deletion." };
  }
  if (reasons.includes("onboarding_incomplete") &&
      !reasons.some(reason => ["profile_suspended", "account_banned", "account_shadowbanned"].includes(reason))) {
    return { label: "Incomplete signup", status: "pending", message: reasons.filter(reason => reason !== "profile_paused")
      .map(reason => Object.hasOwn(reasonLabels, reason) ? reasonLabels[reason] : reason.replaceAll("_", " ")).join(" ") };
  }
  if (reasons.length === 1 && reasons[0] === "approved_primary_photo_missing") {
    return { label: "Main photo required", status: "pending", message: reasonLabels.approved_primary_photo_missing };
  }
  if (reasons.length === 1 && reasons[0] === "profile_paused") {
    return { label: "Paused", status: "hidden", message: "Profile paused. The member can resume in Settings." };
  }
  return {
    label: "Hidden",
    status: "hidden",
    message: reasons.map((reason) => Object.hasOwn(reasonLabels, reason)
      ? reasonLabels[reason] : reason.replaceAll("_", " ")).join(" "),
  };
}

export function reminderHealth(scheduled: ScheduledJobs | null) {
  if (!scheduled) return { label: "Unavailable", warning: true, detail: "The scheduler could not be checked." };
  const reminder = scheduled.jobs.find((job) => job.name === "process_member_reminders_daily");
  const autoPause = scheduled.jobs.some((job) => job.name === "hide_inactive_profiles_daily" && job.active);
  const issues: string[] = [];
  if (autoPause) issues.push("The retired automatic pause job is active.");
  if (!reminder) issues.push("The daily reminder job is missing.");
  else if (!reminder.active) issues.push("The daily reminder job is disabled.");
  else if (reminder.last_status === "failed" || reminder.failures_24h > 0) {
    issues.push("A reminder run failed. See Scheduled jobs for details.");
  }
  return issues.length
    ? { label: "Needs attention", warning: true, detail: issues.join(" ") }
    : { label: "Scheduled", warning: false, detail: "Daily reminders are enabled. Automatic pausing is off." };
}

export function directoryStatus(state: string) {
  switch (state) {
    case "signup_started": return { status: "pending", label: "Signup started" };
    case "incomplete": return { status: "pending", label: "Incomplete signup" };
    case "pending_deletion": return { status: "deleted", label: "Deletion requested" };
    case "photo_required": return { status: "pending", label: "Main photo required" };
    default: return { status: state };
  }
}
