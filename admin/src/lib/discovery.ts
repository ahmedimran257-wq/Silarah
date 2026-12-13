import type { DiscoveryEligibilityRow, ScheduledJobs } from "./operations";

const reasonLabels: Record<string, string> = {
  profile_hidden: "Profile hidden. Check the member’s pause setting.",
  profile_paused: "Profile paused. The member can resume in Settings.",
  profile_suspended: "Profile suspended.",
  onboarding_incomplete: "Signup is incomplete.",
  profile_not_approved: "Profile approval is pending.",
  account_deleted: "Account deleted.",
  account_banned: "Account banned.",
  account_shadowbanned: "Account restricted by moderation.",
  approved_primary_photo_missing: "An active, approved main photo is missing. Other approved photos cannot replace it.",
};

// The server checks profile eligibility. It cannot predict any particular
// viewer’s feed, which also depends on safety checks, filters and daily views.
export function discoveryStatus(profile: Pick<DiscoveryEligibilityRow, "eligible" | "exclusion_reasons">) {
  const reasons = profile.exclusion_reasons;
  if (profile.eligible && reasons.length === 0) {
    return { label: "Eligible", status: "visible", message: "Passed the profile checks." };
  }
  if (profile.eligible || reasons.length === 0) {
    return { label: "Check profile", status: "pending", message: "Eligibility could not be confirmed. Review this member’s account." };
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
