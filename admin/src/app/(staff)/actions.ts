"use server";

import { revalidatePath } from "next/cache";
import { redirect } from "next/navigation";
import { z, ZodError } from "zod";
import { requireAdmin, type CurrentAdmin } from "@/lib/auth";
import { can, type AdminAction } from "@/lib/access";
import { createAdminClient } from "@/lib/supabase/admin";
import { createClient } from "@/lib/supabase/server";
import { adminSiteUrl } from "@/lib/staff-access";

const uuidSchema = z.string().uuid();
const reasonSchema = z.string().trim().max(500).optional().default("");
const accountActionSchema = z.object({
  userId: uuidSchema,
  action: z.enum(["suspend", "restore", "ban", "shadowban"]),
  reason: reasonSchema,
}).superRefine((value, ctx) => {
  if (["ban", "shadowban"].includes(value.action) && value.reason.length < 6) {
    ctx.addIssue({ code: "custom", message: "Bans and shadowbans need a short reason for the audit log." });
  }
});
const bulkAccountActionSchema = z.object({
  userIds: z.array(uuidSchema).min(1, "Select at least one member.").max(50),
  action: z.enum(["suspend", "restore", "ban", "shadowban"]),
  reason: z.string().trim().min(6, "Bulk actions require a reason.").max(500),
});
const photoVerificationReviewSchema = z.object({
  submissionId: uuidSchema,
  decision: z.enum(["approve", "reject", "resubmit"]),
  reason: reasonSchema,
  samePerson: z.boolean(),
  clearCapture: z.boolean(),
  currentPhotoMatch: z.boolean(),
}).superRefine((value, ctx) => {
  if (value.decision === "approve" && ![
    value.samePerson,
    value.clearCapture,
    value.currentPhotoMatch,
  ].every(Boolean)) {
    ctx.addIssue({ code: "custom", message: "Complete all three photo checks before approval." });
  }
  if (value.decision !== "approve" && value.reason.trim().length < 6) {
    ctx.addIssue({ code: "custom", message: "Choose a clear resubmission or rejection reason." });
  }
});
const reportSchema = z.object({
  reportId: uuidSchema,
  action: z.enum(["actioned", "dismissed"]),
});
const messageReportSchema = z.object({
  reportId: uuidSchema,
  action: z.enum(["reviewed", "actioned", "dismissed"]),
});
const photoReviewSchema = z.object({
  photoId: uuidSchema,
  decision: z.enum(["approve", "reject"]),
  reason: reasonSchema,
}).superRefine((value, ctx) => {
  if (value.decision === "reject" && value.reason.length < 6) {
    ctx.addIssue({ code: "custom", message: "Tell the member why the photo was rejected." });
  }
});
const campaignSchema = z.object({
  title: z.string().trim().min(3).max(80),
  body: z.string().trim().min(3).max(220),
  deepLink: z.string().trim().max(300).optional().default("")
    .refine((value) => value === "" || /^silarah:\/\/[a-z0-9/_-]*$/i.test(value), "Deep links must start with silarah://"),
  audience: z.enum(["all", "active_7d", "subscribers", "country"]).default("all"),
  countryCode: z.string().trim().toUpperCase().max(2).optional().default(""),
  scheduledAt: z.string().trim().datetime({ offset: true, message: "Choose when the campaign should go out." }),
}).superRefine((value, ctx) => {
  if (value.audience === "country" && !/^[A-Z]{2}$/.test(value.countryCode)) {
    ctx.addIssue({ code: "custom", message: "Country campaigns need a two-letter country code." });
  }
  if (Date.parse(value.scheduledAt) < Date.now() - 60_000) {
    ctx.addIssue({ code: "custom", message: "The schedule is in the past. Choose a future time." });
  }
});
const contentSchema = z.object({
  slug: z.string().trim().regex(/^[a-z0-9][a-z0-9-]{1,80}$/, "Use lowercase letters, numbers and dashes for the slug."),
  locale: z.string().trim().regex(/^[a-z]{2}(-[a-z]{2})?$/, "Use a locale like en or hi-in.").default("en"),
  title: z.string().trim().min(3).max(120),
  body: z.string().trim().min(20, "The page body needs at least 20 characters."),
});
const contentStatusSchema = z.object({
  pageId: uuidSchema,
  status: z.enum(["draft", "published", "archived"]),
});
const successStorySchema = z.object({
  coupleName: z.string().trim().min(2).max(120),
  countryCode: z.string().trim().toUpperCase().max(2).optional().default(""),
  story: z.string().trim().min(20),
  photoPath: z.string().trim().max(500).optional().default(""),
});
const successStoryReviewSchema = z.object({
  storyId: uuidSchema,
  status: z.enum(["published", "rejected", "archived"]),
});
const staffSchema = z.object({
  email: z.string().trim().email(),
  role: z.enum(["support", "moderator", "super_admin"]),
});
const staffUpdateSchema = z.object({
  userId: uuidSchema,
  role: z.enum(["support", "moderator", "super_admin"]),
  status: z.enum(["active", "revoked"]),
  mfaRequired: z.boolean(),
});
const revealSchema = z.object({
  userId: uuidSchema,
  reason: z.enum([
    "Member support request",
    "Safety investigation",
    "Legal or privacy request",
    "Account recovery",
  ]),
});

// Mirrors the role list each RPC enforces in the database, so staff get a
// clear message instead of a database refusal.
function assertCan(admin: CurrentAdmin, action: AdminAction) {
  if (!can(admin.role, action)) {
    throw new Error("UNAUTHORIZED: Your staff role cannot perform this action.");
  }
}

function assertAccountActionRole(admin: CurrentAdmin, action: string) {
  assertCan(admin, ["ban", "shadowban"].includes(action) ? "banAccounts" : "moderateAccounts");
}

function formString(formData: FormData, key: string) {
  return String(formData.get(key) ?? "");
}

async function run(name: string, values: Record<string, unknown>) {
  const supabase = await createClient();
  const { error } = await supabase.rpc(name, values);
  if (error) throw new Error(error.message);
}

async function claimWorkItem(itemType: "report" | "photo" | "message_report", itemId: string) {
  await run("admin_claim_work_item", {
    p_item_type: itemType,
    p_item_id: itemId,
  });
}

class UserFacingError extends Error {}

function actionMessage(error: unknown) {
  if (error instanceof UserFacingError) return error.message;
  if (error instanceof ZodError) {
    return error.issues[0]?.message ?? "Check the form and try again.";
  }
  if (error instanceof Error && error.message.startsWith("UNAUTHORIZED:")) {
    return "Your staff role cannot perform this action.";
  }
  if (error instanceof Error && error.message.includes("already being reviewed")) {
    return "Another moderator is reviewing this item. Try again in a few minutes.";
  }
  return "The action could not be completed. Refresh and try again.";
}

function isNextRedirect(error: unknown) {
  return (
    typeof error === "object" &&
    error !== null &&
    "digest" in error &&
    String((error as { digest?: unknown }).digest).startsWith("NEXT_REDIRECT")
  );
}

// Keep the operator's search, tab and page after a decision. Only same-page
// relative targets are accepted.
function returnTarget(path: string, formData?: FormData) {
  const raw = formData ? formString(formData, "returnTo") : "";
  if (!raw.startsWith(path) || raw.startsWith("//") || /[\r\n\\]/.test(raw)) return { path, query: new URLSearchParams() };
  const url = new URL(raw, "https://admin.invalid");
  // Same page or one of its sub-pages (e.g. /users/<id> after a decision).
  if (url.pathname !== path && !url.pathname.startsWith(`${path}/`)) return { path, query: new URLSearchParams() };
  url.searchParams.delete("admin_error");
  url.searchParams.delete("admin_success");
  return { path: url.pathname, query: url.searchParams };
}

function withNotice(
  target: { path: string; query: URLSearchParams },
  key: "admin_error" | "admin_success",
  message: string,
): never {
  const query = new URLSearchParams(target.query);
  query.set(key, message);
  redirect(`${target.path}?${query.toString()}`);
}

async function guardedAction(
  path: string,
  work: () => Promise<void | string>,
  successMessage = "Action completed.",
  formData?: FormData,
) {
  const target = returnTarget(path, formData);
  let message = successMessage;
  try {
    // Work may return a more specific success message.
    const result = await work();
    if (typeof result === "string") message = result;
  } catch (error) {
    if (isNextRedirect(error)) throw error;
    withNotice(target, "admin_error", actionMessage(error));
  }
  // The layout re-renders with the action response, so the sidebar counts
  // update together with the page.
  revalidatePath(path);
  withNotice(target, "admin_success", message);
}

export async function accountAction(formData: FormData) {
  await guardedAction("/users", async () => {
    const admin = await requireAdmin();
    const parsed = accountActionSchema.parse({
      userId: formData.get("userId"),
      action: formData.get("action"),
      reason: formString(formData, "reason"),
    });
    assertAccountActionRole(admin, parsed.action);
    await run("admin_account_action", { p_user_id: parsed.userId, p_action: parsed.action, p_reason: parsed.reason });
  }, "Member updated.", formData);
}
export async function bulkAccountAction(formData: FormData) {
  await guardedAction("/users", async () => {
    const admin = await requireAdmin();
    const parsed = bulkAccountActionSchema.parse({
      userIds: formData.getAll("userIds"),
      action: formData.get("action"),
      reason: formString(formData, "reason"),
    });
    assertAccountActionRole(admin, parsed.action);
    await run("admin_bulk_account_action", {
      p_user_ids: parsed.userIds,
      p_action: parsed.action,
      p_reason: parsed.reason,
    });
  }, "Bulk action completed.", formData);
}

export type RevealState =
  | { status: "idle" }
  | { status: "revealed"; userId: string; name: string; email: string | null }
  | { status: "error"; message: string };

// A POST, not a GET link: the audited read happens once per deliberate click
// and never on refresh, back-navigation or link prefetch.
export async function revealUserPii(_previous: RevealState, formData: FormData): Promise<RevealState> {
  try {
    const admin = await requireAdmin();
    assertCan(admin, "revealPii");
    const parsed = revealSchema.parse({
      userId: formData.get("userId"),
      reason: formData.get("reason"),
    });
    const supabase = await createClient();
    const { data, error } = await supabase.rpc("admin_reveal_user_pii", {
      p_user_id: parsed.userId,
      p_reason: parsed.reason,
    });
    if (error) throw new Error(error.message);
    const row = (data as { user_id: string; name: string; email: string | null }[])[0];
    if (!row) return { status: "error", message: "No member was found for this ID." };
    return { status: "revealed", userId: row.user_id, name: row.name, email: row.email };
  } catch (error) {
    if (isNextRedirect(error)) throw error;
    return { status: "error", message: actionMessage(error) };
  }
}

export async function reviewPhotoVerification(formData: FormData) {
  await guardedAction("/photo-verification", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "reviewPhotos");
    const parsed = photoVerificationReviewSchema.parse({
      submissionId: formData.get("submissionId"),
      decision: formData.get("decision"),
      reason: formString(formData, "reason"),
      samePerson: formData.get("samePerson") === "on",
      clearCapture: formData.get("clearCapture") === "on",
      currentPhotoMatch: formData.get("currentPhotoMatch") === "on",
    });
    await run("admin_review_photo_verification", {
      p_submission_id: parsed.submissionId,
      p_decision: parsed.decision,
      p_reason: parsed.reason,
      p_same_person: parsed.samePerson,
      p_clear_capture: parsed.clearCapture,
      p_current_photo_match: parsed.currentPhotoMatch,
    });
    // Delete captures immediately after the decision. The five-minute worker
    // remains an idempotent fallback for storage or network failures.
    const service = createAdminClient();
    const { data: claimed } = await service.rpc(
      "checkout_photo_verification_purges",
      { p_limit: 25 },
    );
    const current = (claimed ?? []).find(
      (row: { submission_id?: string }) => row.submission_id === parsed.submissionId,
    );
    if (current) {
      const paths = [current.neutral_path, current.smile_path, current.blink_path]
        .filter((path): path is string => typeof path === "string" && path.length > 0);
      const { error: removeError } = paths.length === 0
        ? { error: null }
        : await service.storage.from("photo-verification-captures").remove(paths);
      await service.rpc("finish_photo_verification_purge", {
        p_submission_id: parsed.submissionId,
        p_success: !removeError,
        p_error: removeError?.message ?? null,
      });
    }
  }, "Photo check saved. Capture deletion has started.", formData);
}
export async function resolveReport(formData: FormData) {
  await guardedAction("/moderation", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "resolveReports");
    const parsed = reportSchema.parse({
      reportId: formData.get("reportId"),
      action: formData.get("action"),
    });
    await claimWorkItem("report", parsed.reportId);
    await run("admin_resolve_report", { p_report_id: parsed.reportId, p_action: parsed.action });
  }, "Report decision saved.", formData);
}
export async function holdReportedMessage(formData: FormData) {
  await guardedAction("/moderation", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "resolveReports");
    const id = uuidSchema.parse(formData.get("reportId"));
    await claimWorkItem("message_report", id);
    await run("admin_hold_reported_message", { p_report_id: id });
  }, "Message hidden from new reads. Review remains open.", formData);
}

export async function resolveMessageReport(formData: FormData) {
  await guardedAction("/moderation", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "resolveReports");
    const parsed = messageReportSchema.parse({
      reportId: formData.get("reportId"),
      action: formData.get("action"),
    });
    await claimWorkItem("message_report", parsed.reportId);
    await run("admin_resolve_message_report", {
      p_report_id: parsed.reportId,
      p_action: parsed.action,
    });
  }, "Message report decision saved.", formData);
}
export async function reviewPhoto(formData: FormData) {
  await guardedAction("/moderation", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "reviewPhotos");
    const parsed = photoReviewSchema.parse({
      photoId: formData.get("photoId"),
      decision: formData.get("decision"),
      reason: formString(formData, "reason") || (formData.get("decision") === "approve" ? "Manual profile photo review approved." : ""),
    });
    await claimWorkItem("photo", parsed.photoId);
    await run("admin_review_photo", { p_photo_id: parsed.photoId, p_decision: parsed.decision, p_reason: parsed.reason });
  }, "Photo decision saved.", formData);
}
export async function createCampaign(formData: FormData) {
  await guardedAction("/campaigns", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageCampaigns");
    const parsed = campaignSchema.parse({
      title: formData.get("title"),
      body: formData.get("body"),
      deepLink: formData.get("deepLink") ?? "",
      audience: formData.get("audience") || "all",
      countryCode: formData.get("countryCode") ?? "",
      scheduledAt: formData.get("scheduledAt"),
    });
    await run("admin_create_push_campaign", {
      p_title: parsed.title,
      p_body: parsed.body,
      p_deep_link: parsed.deepLink,
      p_audience: parsed.audience,
      p_country_code: parsed.audience === "country" ? parsed.countryCode : "",
      p_scheduled_at: parsed.scheduledAt,
    });
  }, "Campaign draft created. Queue it when you are ready.", formData);
}
export async function queueCampaign(formData: FormData) {
  await guardedAction("/campaigns", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageCampaigns");
    await run("admin_queue_push_campaign", { p_campaign_id: uuidSchema.parse(formData.get("campaignId")) });
  }, "Campaign queued for delivery.", formData);
}
export async function upsertContentPage(formData: FormData) {
  await guardedAction("/content", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "publishContent");
    const parsed = contentSchema.parse({
      slug: formData.get("slug"),
      locale: formData.get("locale") || "en",
      title: formData.get("title"),
      body: formData.get("body"),
    });
    await run("admin_upsert_content_page", {
      p_slug: parsed.slug,
      p_locale: parsed.locale,
      p_title: parsed.title,
      p_body: parsed.body,
    });
  }, "Page saved.", formData);
}
export async function setContentStatus(formData: FormData) {
  await guardedAction("/content", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "publishContent");
    const parsed = contentStatusSchema.parse({
      pageId: formData.get("pageId"),
      status: formData.get("status"),
    });
    await run("admin_set_content_status", { p_page_id: parsed.pageId, p_status: parsed.status });
  }, "Page status updated.", formData);
}
export async function addSuccessStory(formData: FormData) {
  await guardedAction("/stories", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageStories");
    const parsed = successStorySchema.parse({
      coupleName: formData.get("coupleName"),
      countryCode: formData.get("countryCode") ?? "",
      story: formData.get("story"),
      photoPath: formData.get("photoPath") ?? "",
    });
    await run("admin_add_success_story", {
      p_couple_name: parsed.coupleName,
      p_country_code: parsed.countryCode,
      p_story: parsed.story,
      p_photo_path: parsed.photoPath,
    });
  }, "Story added.", formData);
}
export async function reviewSuccessStory(formData: FormData) {
  await guardedAction("/stories", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageStories");
    const parsed = successStoryReviewSchema.parse({
      storyId: formData.get("storyId"),
      status: formData.get("status"),
    });
    await run("admin_review_success_story", { p_story_id: parsed.storyId, p_status: parsed.status });
  }, "Story updated.", formData);
}

// Invites always send an email the panel writes itself (migration 342): the
// person gets a one-time link to choose a password and set up an
// authenticator. Most staff are Silarah members too, so an existing account
// is reused instead of failing as "already registered".
export async function inviteStaffMember(formData: FormData) {
  await guardedAction("/staff", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageStaff");
    const parsed = staffSchema.parse({
      email: formData.get("email"),
      role: formData.get("role"),
    });

    // Sign-up is closed to addresses that did not go through the app's
    // consent step (migration 315); this authorises this one address for an
    // hour so the account below can be created.
    await run("admin_prepare_staff_invite", { p_email: parsed.email });

    const adminClient = createAdminClient();
    const { error: createError } = await adminClient.auth.admin.createUser({
      email: parsed.email,
      email_confirm: true,
      user_metadata: { staff: true },
    });
    const existing = Boolean(createError && /already|registered|exists/i.test(createError.message));
    if (createError && !existing) throw new Error(createError.message);

    const userId = await runAccountRpc<string>("admin_add_staff_member", {
      p_email: parsed.email,
      p_role: parsed.role,
    });
    await runAccountRpc("admin_send_staff_access", {
      p_user_id: userId,
      p_kind: "invite",
      p_base_url: adminSiteUrl(),
    });
    return existing
      ? `Invite emailed to ${parsed.email}. They already have a Silarah account, so they sign in with it; the link (72 hours) lets them choose a password.`
      : `Invite emailed to ${parsed.email}. The link works for 72 hours.`;
  }, "Staff invite sent.", formData);
}

const staffTargetSchema = z.object({ userId: uuidSchema });
const staffReasonSchema = z.object({
  userId: uuidSchema,
  reason: z.string().trim().min(6, "Give a reason of at least 6 characters for the audit log.").max(500),
});

/** Super admin: email a fresh invite or a password-reset link. */
export async function sendStaffAccessLink(formData: FormData) {
  await guardedAction("/staff", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageStaff");
    const { userId } = staffTargetSchema.parse({ userId: formData.get("userId") });
    const kind = formData.get("kind") === "reset" ? "reset" : "invite";
    await runAccountRpc("admin_send_staff_access", {
      p_user_id: userId,
      p_kind: kind,
      p_base_url: adminSiteUrl(),
    });
    return kind === "invite"
      ? "A new invite was emailed. Older links stop working; this one works for 72 hours."
      : "A password-reset link was emailed. It works once, for one hour.";
  }, "Sent.", formData);
}

/** Super admin: someone lost their phone; they set up a new authenticator at next sign-in. */
export async function resetStaffAuthenticator(formData: FormData) {
  await guardedAction("/staff", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageStaff");
    const parsed = staffReasonSchema.parse({ userId: formData.get("userId"), reason: formData.get("reason") ?? "" });
    await runAccountRpc("admin_reset_staff_mfa", { p_user_id: parsed.userId, p_reason: parsed.reason });
  }, "Authenticator removed and admin sessions ended. They set up a new one at their next sign-in.", formData);
}

/** Super admin: take someone off the staff list; their member account stays. */
export async function removeStaffMember(formData: FormData) {
  await guardedAction("/staff", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageStaff");
    const parsed = staffReasonSchema.parse({ userId: formData.get("userId"), reason: formData.get("reason") ?? "" });
    if (parsed.userId === admin.id) throw new UserFacingError("You cannot remove yourself. Ask another super admin.");
    await runAccountRpc("admin_remove_staff_member", { p_user_id: parsed.userId, p_reason: parsed.reason });
  }, "Removed from staff. Their admin sessions ended; any Silarah member account is unchanged.", formData);
}

/** Moderators: end every sign-in of a member (lost phone, account taken over). */
export async function signOutMemberEverywhere(formData: FormData) {
  await guardedAction("/users", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "moderateAccounts");
    const parsed = staffReasonSchema.parse({ userId: formData.get("userId"), reason: formData.get("reason") ?? "" });
    const ended = await runAccountRpc<number>("admin_sign_out_member", { p_user_id: parsed.userId, p_reason: parsed.reason });
    return ended === 0 ? "The member had no active sign-ins." : `Signed out of ${ended} ${ended === 1 ? "device" : "devices"}. They must sign in again.`;
  }, "Signed out.", formData);
}
export async function updateStaffMember(formData: FormData) {
  await guardedAction("/staff", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageStaff");
    const parsed = staffUpdateSchema.parse({
      userId: formData.get("userId"),
      role: formData.get("role"),
      status: formData.get("status"),
      mfaRequired: formData.get("mfaRequired") === "on",
    });
    if (parsed.userId === admin.id && (parsed.status !== "active" || parsed.role !== "super_admin")) {
      throw new UserFacingError("You cannot demote or revoke your own access. Ask another super admin.");
    }
    await run("admin_update_staff_member", {
      p_user_id: parsed.userId,
      p_role: parsed.role,
      p_status: parsed.status,
      p_mfa_required: parsed.mfaRequired,
    });
  }, "Staff member updated.", formData);
}
export async function markAdminNotificationRead(formData: FormData) {
  await guardedAction("/inbox", async () => {
    await requireAdmin();
    await run("admin_mark_notification_read", {
      p_notification_id: uuidSchema.parse(formString(formData, "notificationId")),
    });
  }, "Marked as read.", formData);
}
export async function markAllAdminNotificationsRead(formData?: FormData) {
  await guardedAction("/inbox", async () => {
    await requireAdmin();
    await run("admin_mark_all_notifications_read", {});
  }, "All alerts marked as read.", formData);
}


const deletionSchema = z.object({
  userId: uuidSchema,
  reason: z.string().trim()
    .min(6, "Give a reason of at least 6 characters for the audit log.")
    .max(500),
  immediate: z.enum(["true", "false"]).default("false"),
});
const testPremiumSchema = z.object({
  userId: uuidSchema,
  days: z.coerce.number().int().min(1, "Choose 1 to 7 days.").max(7, "Choose 1 to 7 days."),
  note: z.string().trim().max(200).optional().default(""),
});

// Database messages that are safe and useful to show to staff as written.
const accountErrors = [
  "already scheduled or removed",
  "purge has already started",
  "Only an active, unbanned member",
  "1 to 7 days",
  "already removed",
  "2 to 80 characters",
  "1 to 80 characters",
  "10 to 300 characters",
  "listed app screens",
  "cannot receive messages",
  "30 member messages this hour",
  "3 to 2000 characters",
  "at least 6 characters",
  "No account uses this email address",
  "More than one account matches",
  "Enter the full email address",
  "received date must be within",
  "Only a super admin can delete immediately",
  // Voice calling settings and jobs (migration 339).
  "must be between",
  "cannot be changed here",
  "must be a whole number",
  "Nothing changed",
  "plan reminder must not",
  "not waiting for a retry",
  "Notification jobs are not retried",
  "already queued again",
  // Staff access (migration 342).
  "cannot remove yourself",
  "Use your own Security check page",
  "Sign yourself out from the menu",
  "cannot_remove_last_super_admin",
  "staff_member_not_found",
];

async function runAccountRpc<T>(name: string, values: Record<string, unknown>) {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc(name, values);
  if (error) {
    const known = accountErrors.find((fragment) => error.message.includes(fragment));
    if (known === "cannot_remove_last_super_admin") throw new UserFacingError("Keep at least one active super admin.");
    if (known === "staff_member_not_found") throw new UserFacingError("That person is not on the active staff list.");
    if (known) throw new UserFacingError(error.message);
    throw new Error(error.message);
  }
  return data as T;
}

// Deletion controls appear on the queue and on a member's page; return to
// whichever one was used.
function deletionReturnPath(formData: FormData) {
  return formString(formData, "returnTo").startsWith("/users/") ? "/users" : "/deletions";
}

export async function scheduleAccountDeletion(formData: FormData) {
  const immediate = formString(formData, "immediate") === "true";
  await guardedAction(deletionReturnPath(formData), async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageDeletions");
    const parsed = deletionSchema.parse({
      userId: formData.get("userId"),
      reason: formData.get("reason"),
      immediate: immediate ? "true" : "false",
    });
    await runAccountRpc("admin_schedule_account_deletion", {
      p_user_id: parsed.userId,
      p_reason: parsed.reason,
      p_immediate: parsed.immediate === "true",
    });
  }, immediate
    ? "Deletion started. The account will be purged within minutes and the member emailed."
    : "Deletion scheduled for 30 days from now. The member has been emailed.", formData);
}

const emailDeletionSchema = z.object({
  email: z.string().trim().toLowerCase()
    .email("Enter the full email address the request came from.")
    .max(320),
  receivedOn: z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Choose the date the email arrived."),
  note: z.string().trim().max(400).optional(),
});

// A member who emails privacy@ instead of using the app. The database only
// accepts an exact match with the registered address, which is the ownership
// check the public deletion page promises.
export async function recordEmailDeletionRequest(formData: FormData) {
  await guardedAction("/deletions", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "recordEmailDeletion");
    const immediate = formString(formData, "immediate") === "true";
    if (immediate) assertCan(admin, "manageDeletions");
    const parsed = emailDeletionSchema.parse({
      email: formData.get("email"),
      receivedOn: formData.get("receivedOn"),
      note: formString(formData, "note") || undefined,
    });
    const result = await runAccountRpc<{ status: string; purgeAfter: string | null }>(
      "admin_record_email_deletion_request",
      {
        p_email: parsed.email,
        // Start of that day in India, so "today" is never in the future.
        p_received_at: `${parsed.receivedOn}T00:00:00+05:30`,
        p_note: parsed.note ?? null,
        p_immediate: immediate,
      },
    );
    const purgeOn = result?.purgeAfter
      ? new Date(result.purgeAfter).toLocaleDateString("en-IN", { day: "numeric", month: "short", year: "numeric", timeZone: "Asia/Kolkata" })
      : null;
    if (result?.status === "already_pending") {
      return `This account is already waiting for deletion${purgeOn ? ` (purge on ${purgeOn})` : ""}. Nothing changed.`;
    }
    if (result?.status === "deleting_now") {
      return "Deletion started. The account will be purged within minutes and the member emailed.";
    }
    return `Deletion scheduled${purgeOn ? ` for ${purgeOn}` : ""}. The member has been emailed and can still cancel by signing in.`;
  }, "Request recorded.", formData);
}

export async function cancelAccountDeletion(formData: FormData) {
  await guardedAction(deletionReturnPath(formData), async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageDeletions");
    const parsed = deletionSchema.parse({
      userId: formData.get("userId"),
      reason: formData.get("reason"),
    });
    const cancelled = await runAccountRpc<boolean>("admin_cancel_account_deletion", {
      p_user_id: parsed.userId,
      p_reason: parsed.reason,
    });
    if (!cancelled) throw new UserFacingError("This account is not waiting for deletion.");
  }, "Deletion cancelled. The member has been emailed.", formData);
}

export async function grantTestPremium(formData: FormData) {
  await guardedAction("/users", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "grantTestPremium");
    const parsed = testPremiumSchema.parse({
      userId: formData.get("userId"),
      days: formData.get("days"),
      note: formData.get("note") ?? "",
    });
    await runAccountRpc("admin_grant_test_premium", {
      p_user_id: parsed.userId,
      p_days: parsed.days,
      p_note: parsed.note,
    });
  }, "Complimentary Premium granted.", formData);
}

export async function revokeTestPremium(formData: FormData) {
  await guardedAction("/users", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "grantTestPremium");
    const userId = uuidSchema.parse(formData.get("userId"));
    await runAccountRpc("admin_revoke_test_premium", { p_user_id: userId });
  }, "Complimentary Premium removed.", formData);
}

const reasonedSchema = z.object({
  reason: z.string().trim()
    .min(6, "Give a reason of at least 6 characters for the audit log.")
    .max(500),
});

export async function setPhotoSafetyHold(formData: FormData) {
  await guardedAction("/users", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "removePhotos");
    const photoId = uuidSchema.parse(formData.get("photoId"));
    const hold = z.enum(["hold", "release"]).parse(formData.get("mode"));
    const { reason } = reasonedSchema.parse({ reason: formData.get("reason") });
    await runAccountRpc("admin_set_photo_safety_hold", {
      p_photo_id: photoId, p_hold: hold === "hold", p_reason: reason,
    });
  }, "Photo access updated. Check visibility before closing the report.", formData);
}

export async function removeMemberPhoto(formData: FormData) {
  await guardedAction("/users", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "removePhotos");
    const photoId = uuidSchema.parse(formData.get("photoId"));
    const { reason } = reasonedSchema.parse({ reason: formData.get("reason") });
    await runAccountRpc("admin_remove_member_photo", { p_photo_id: photoId, p_reason: reason });
  }, "Photo removed. The file is deleted shortly and the member has been told.", formData);
}

export async function sendMemberMessage(formData: FormData) {
  await guardedAction("/users", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "messageMembers");
    const parsed = z.object({
      userId: uuidSchema,
      title: z.string().trim().min(1, "Add a title.").max(80, "Keep the title under 80 characters."),
      body: z.string().trim().min(10, "Write at least 10 characters.").max(300, "Keep the message under 300 characters."),
      link: z.string().trim().max(60).optional().default(""),
    }).parse({
      userId: formData.get("userId"),
      title: formData.get("title"),
      body: formData.get("body"),
      link: formData.get("link") ?? "",
    });
    await runAccountRpc("admin_send_member_notification", {
      p_user_id: parsed.userId,
      p_title: parsed.title,
      p_body: parsed.body,
      p_deep_link: parsed.link || null,
    });
  }, "Message sent to the member.", formData);
}

export async function addMemberNote(formData: FormData) {
  await guardedAction("/users", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "writeNotes");
    const userId = uuidSchema.parse(formData.get("userId"));
    const body = z.string().trim().min(3, "Write at least 3 characters.").max(2000)
      .parse(formData.get("body"));
    await runAccountRpc("admin_add_member_note", { p_user_id: userId, p_body: body });
  }, "Note added.", formData);
}

export async function removeGuardianLink(formData: FormData) {
  await guardedAction("/users", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "removeGuardian");
    const userId = uuidSchema.parse(formData.get("userId"));
    const { reason } = reasonedSchema.parse({ reason: formData.get("reason") });
    const removed = await runAccountRpc<boolean>("admin_remove_guardian_link", { p_user_id: userId, p_reason: reason });
    if (!removed) throw new UserFacingError("This member has no linked guardian.");
  }, "Guardian link removed.", formData);
}

export async function saveBlockedTerm(formData: FormData) {
  await guardedAction("/chat-filter", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageChatFilter");
    const parsed = z.object({
      term: z.string().trim().min(2, "Enter at least 2 characters.").max(80),
      severity: z.enum(["block", "flag"]),
      reason: z.string().trim().max(200).optional().default(""),
    }).parse({
      term: formData.get("term"),
      severity: formData.get("severity"),
      reason: formData.get("reason") ?? "",
    });
    await runAccountRpc("admin_upsert_blocked_term", {
      p_term: parsed.term,
      p_severity: parsed.severity,
      p_reason: parsed.reason,
    });
  }, "Chat filter updated.", formData);
}

export async function deleteBlockedTerm(formData: FormData) {
  await guardedAction("/chat-filter", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageChatFilter");
    const term = z.string().trim().min(1).max(80).parse(formData.get("term"));
    await runAccountRpc("admin_delete_blocked_term", { p_term: term });
  }, "Removed from the chat filter.", formData);
}

export async function endReferralGrant(formData: FormData) {
  await guardedAction("/referrals", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "endReferralGrants");
    const grantId = uuidSchema.parse(formData.get("grantId"));
    const { reason } = reasonedSchema.parse({ reason: formData.get("reason") });
    const ended = await runAccountRpc<boolean>("admin_end_referral_grant", { p_grant_id: grantId, p_reason: reason });
    if (!ended) throw new UserFacingError("This reward has already ended.");
  }, "Referral reward ended.", formData);
}

// ---------------------------------------------------------------------------
// Voice calling (docs/voice_calling_spec.md 12.8)
// ---------------------------------------------------------------------------

const callSwitchSchema = z.object({
  enabled: z.enum(["true", "false"]),
  note: z.string().trim().min(6, "Say why calling is being switched, for the audit log.").max(500),
});

/** Super admin only; admin_set_calls_enabled writes the audit log entry. */
export async function setCallsEnabled(formData: FormData) {
  await guardedAction("/calls", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "switchCalls");
    const parsed = callSwitchSchema.parse({
      enabled: formData.get("enabled"),
      note: formData.get("note") ?? "",
    });
    await run("admin_set_calls_enabled", { p_enabled: parsed.enabled === "true", p_note: parsed.note });
    return parsed.enabled === "true" ? "Calling is on for members." : "Calling is off. Live calls end within seconds.";
  }, "Saved.", formData);
}

const callMinutesSchema = z.object({
  userId: uuidSchema,
  minutes: z.coerce.number().int().min(-1000).max(1000).refine((v) => v !== 0, "Enter a number of minutes."),
  reason: z.string().trim().min(6, "Give a reason of at least 6 characters for the audit log.").max(500),
});

const claimCallPackSchema = z.object({
  eventId: z.string().trim().min(8).max(200),
  userId: uuidSchema,
  reason: z.string().trim().min(6, "Give a reason of at least 6 characters for the audit log.").max(500),
});

/** Credits a paid pack that matched no member (spec 6.3); audited in the database. */
export async function claimCallPack(formData: FormData) {
  await guardedAction("/calls", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "claimCallPacks");
    const parsed = claimCallPackSchema.parse({
      eventId: formData.get("eventId"),
      userId: formData.get("userId"),
      reason: formData.get("reason") ?? "",
    });
    const result = await runAccountRpc<{ applied?: boolean; reason?: string; minutes?: number }>(
      "admin_claim_unclaimed_call_pack",
      { p_event_id: parsed.eventId, p_user: parsed.userId, p_reason: parsed.reason },
    );
    if (result?.applied) return `${result.minutes ?? 0} pack minutes credited to the member.`;
    if (result?.reason === "duplicate") return "This purchase was already credited, so it is marked as handled.";
    throw new UserFacingError(
      result?.reason === "unknown_user"
        ? "No active member has that ID."
        : result?.reason === "already_claimed"
          ? "This pack was already credited."
          : "The pack could not be credited.",
    );
  }, "Saved.", formData);
}

/** Support correction of pack minutes; ledger + audit log in the database. */
export async function adjustCallMinutes(formData: FormData) {
  await guardedAction("/calls", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "adjustCallMinutes");
    const parsed = callMinutesSchema.parse({
      userId: formData.get("userId"),
      minutes: formData.get("minutes"),
      reason: formData.get("reason") ?? "",
    });
    const balance = await runAccountRpc<number>("admin_adjust_call_minutes", {
      p_user: parsed.userId,
      p_pack_minutes: parsed.minutes,
      p_reason: parsed.reason,
    });
    return `Pack minutes adjusted. New balance: ${balance}.`;
  }, "Saved.", formData);
}

const callSettingKeys = [
  "monthly_cap_minutes", "included_minutes", "max_hold_minutes", "unanswered_call_limit",
  "ring_timeout_seconds", "join_timeout_seconds", "connect_allowance_seconds",
  "plan_min_lead_minutes", "plan_max_days_ahead", "plan_window_minutes",
  "plan_reminder_minutes", "plan_max_open", "plan_max_per_chat_day",
] as const;

const callSettingsSchema = z.object({
  values: z.record(z.enum(callSettingKeys), z.coerce.number().int("Use whole numbers.").min(0).max(1_000_000)),
  reason: z.string().trim().min(6, "Give a reason of at least 6 characters for the audit log.").max(500),
});

/**
 * Super admin only. The form sends every value; only the ones that differ
 * from the current setting are sent, and admin_update_call_settings checks
 * the bounds and writes the audit log entry.
 */
export async function updateCallSettings(formData: FormData) {
  await guardedAction("/calls", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "tuneCalls");
    const changed: Record<string, string> = {};
    for (const key of callSettingKeys) {
      const raw = formString(formData, key).trim();
      if (raw === "") continue;
      if (raw !== formString(formData, `current_${key}`).trim()) changed[key] = raw;
    }
    const parsed = callSettingsSchema.parse({ values: changed, reason: formData.get("reason") ?? "" });
    if (Object.keys(parsed.values).length === 0) {
      throw new UserFacingError("Nothing changed: every value is already in force.");
    }
    const result = await runAccountRpc<{ changed?: Record<string, unknown> }>("admin_update_call_settings", {
      p_changes: parsed.values,
      p_reason: parsed.reason,
    });
    const count = Object.keys(result?.changed ?? {}).length;
    return `${count} calling ${count === 1 ? "setting" : "settings"} changed. Members see the new rules on their next refresh.`;
  }, "Saved.", formData);
}

/** Super admin only: re-run one failed calling job; audited in the database. */
export async function retryCallJob(formData: FormData) {
  await guardedAction("/calls", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "retryCallJobs");
    const parsed = z.object({
      jobId: z.coerce.number().int().positive(),
      reason: z.string().trim().min(6, "Give a reason of at least 6 characters for the audit log.").max(500),
    }).parse({ jobId: formData.get("jobId"), reason: formData.get("reason") ?? "" });
    await runAccountRpc("admin_retry_call_job", { p_job_id: parsed.jobId, p_reason: parsed.reason });
    return "Job queued again. The call worker picks it up within seconds.";
  }, "Saved.", formData);
}

// ---------------------------------------------------------------------------
// Money page (migration 348). Super admin only; the database re-checks the
// role, validates every value and writes the audit log.
// ---------------------------------------------------------------------------

const financeErrors: [string, string][] = [
  ["reason_required", "Give a reason of at least 5 characters for the audit log."],
  ["amount_inr_required", "Enter what this cost in rupees (from your card or bank statement)."],
  ["invalid_date", "Choose a valid date."],
  ["invalid_payout", "Enter the date, month and amount of the payout."],
  ["expense_not_found", "That cost was already removed. Refresh the page."],
  ["payout_not_found", "That payout was already removed. Refresh the page."],
  ["transaction_not_found", "That payment could not be found. Refresh the page."],
  ["finance_settings_gstin_check", "A GSTIN has 15 characters, for example 36ABCDE1234F1Z5."],
  ["finance_settings_check", "Turning GST on needs the date your registration started."],
  ["finance_expenses_check", "GST paid cannot be more than the amount paid."],
  ["violates check constraint", "One of the values is outside what is allowed. Check the form."],
];

async function runFinanceRpc<T>(name: string, values: Record<string, unknown>) {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc(name, values);
  if (error) {
    const known = financeErrors.find(([fragment]) => error.message.includes(fragment));
    if (known) throw new UserFacingError(known[1]);
    throw new Error(error.message);
  }
  return data as T;
}

const isoDate = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Choose a valid date.");
const optionalText = (max: number) => z.string().trim().max(max).optional().default("");
const rupees = z.coerce.number().finite().min(0).max(100_000_000);

const expenseSchema = z.object({
  id: z.union([uuidSchema, z.literal("")]).optional().default(""),
  spentOn: isoDate,
  vendor: z.string().trim().min(2, "Name who you paid (at least 2 characters).").max(120),
  category: z.enum([
    "hosting_database", "calling", "email_messaging", "payments_billing", "domain_website",
    "store_developer", "software_tools", "marketing", "legal_accounting", "devices_hardware",
    "bank_charges", "taxes_government", "people_contractors", "other",
  ]),
  description: optionalText(500),
  currency: z.string().trim().toUpperCase().regex(/^[A-Z]{3}$/, "Use a 3-letter currency such as INR or USD."),
  amount: rupees.refine((value) => value > 0, "Enter the amount paid."),
  amountInr: z.union([rupees, z.literal("")]).optional(),
  gstPaid: rupees.optional().default(0),
  invoiceRef: optionalText(120),
  paymentMethod: z.enum(["card", "upi", "bank_transfer", "cash", "store_deduction", "other"]),
  recurring: z.enum(["none", "monthly", "yearly"]),
});

export async function saveFinanceExpense(formData: FormData) {
  await guardedAction("/money", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageFinance");
    const parsed = expenseSchema.parse({
      id: formString(formData, "id"),
      spentOn: formData.get("spentOn"),
      vendor: formData.get("vendor"),
      category: formData.get("category"),
      description: formString(formData, "description"),
      currency: formString(formData, "currency") || "INR",
      amount: formData.get("amount"),
      amountInr: formString(formData, "amountInr"),
      gstPaid: formString(formData, "gstPaid") || 0,
      invoiceRef: formString(formData, "invoiceRef"),
      paymentMethod: formData.get("paymentMethod"),
      recurring: formData.get("recurring"),
    });
    const amountInr = parsed.currency === "INR" ? parsed.amount : Number(parsed.amountInr || 0);
    if (!(amountInr > 0)) throw new UserFacingError("Enter what this cost in rupees (from your card or bank statement).");
    if (parsed.gstPaid > amountInr) throw new UserFacingError("GST paid cannot be more than the amount paid.");
    await runFinanceRpc("admin_finance_save_expense", {
      p_id: parsed.id || null,
      p_spent_on: parsed.spentOn,
      p_vendor: parsed.vendor,
      p_category: parsed.category,
      p_description: parsed.description,
      p_currency: parsed.currency,
      p_amount: parsed.amount,
      p_amount_inr: amountInr,
      p_gst_paid_inr: parsed.gstPaid,
      p_invoice_ref: parsed.invoiceRef,
      p_payment_method: parsed.paymentMethod,
      p_recurring: parsed.recurring,
    });
    return parsed.id ? "Cost updated." : "Cost added.";
  }, "Saved.", formData);
}

const removeSchema = z.object({
  id: uuidSchema,
  reason: z.string().trim().min(5, "Give a reason of at least 5 characters for the audit log.").max(500),
});

export async function deleteFinanceExpense(formData: FormData) {
  await guardedAction("/money", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageFinance");
    const parsed = removeSchema.parse({ id: formData.get("id"), reason: formData.get("reason") });
    await runFinanceRpc("admin_finance_delete_expense", { p_id: parsed.id, p_reason: parsed.reason });
    return "Cost removed. It stays in the audit trail.";
  }, "Removed.", formData);
}

export async function copyRecurringExpenses(formData: FormData) {
  await guardedAction("/money", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageFinance");
    const month = isoDate.parse(formData.get("month"));
    const added = await runFinanceRpc<number>("admin_finance_copy_recurring", { p_month: month });
    return added === 0
      ? "Nothing to copy: every monthly cost is already recorded for this month."
      : `Added ${added} monthly ${added === 1 ? "cost" : "costs"} from last month. Check the amounts against your bills.`;
  }, "Done.", formData);
}

const payoutSchema = z.object({
  id: z.union([uuidSchema, z.literal("")]).optional().default(""),
  receivedOn: isoDate,
  periodMonth: z.string().regex(/^\d{4}-\d{2}$/, "Choose the month the payout is for."),
  amount: z.coerce.number().finite().refine((value) => value !== 0 && Math.abs(value) <= 100_000_000, "Enter the amount received."),
  source: z.enum(["google_play", "other"]),
  reference: optionalText(120),
  note: optionalText(500),
});

export async function saveFinancePayout(formData: FormData) {
  await guardedAction("/money", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageFinance");
    const parsed = payoutSchema.parse({
      id: formString(formData, "id"),
      receivedOn: formData.get("receivedOn"),
      periodMonth: formData.get("periodMonth"),
      amount: formData.get("amount"),
      source: formData.get("source"),
      reference: formString(formData, "reference"),
      note: formString(formData, "note"),
    });
    await runFinanceRpc("admin_finance_save_payout", {
      p_id: parsed.id || null,
      p_received_on: parsed.receivedOn,
      p_source: parsed.source,
      p_period_month: `${parsed.periodMonth}-01`,
      p_amount_inr: parsed.amount,
      p_reference: parsed.reference,
      p_note: parsed.note,
    });
    return parsed.id ? "Payout updated." : "Payout recorded.";
  }, "Saved.", formData);
}

export async function deleteFinancePayout(formData: FormData) {
  await guardedAction("/money", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageFinance");
    const parsed = removeSchema.parse({ id: formData.get("id"), reason: formData.get("reason") });
    await runFinanceRpc("admin_finance_delete_payout", { p_id: parsed.id, p_reason: parsed.reason });
    return "Payout removed. It stays in the audit trail.";
  }, "Removed.", formData);
}

export async function setFinanceTransactionExcluded(formData: FormData) {
  await guardedAction("/money", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageFinance");
    const parsed = removeSchema.extend({ excluded: z.enum(["true", "false"]) }).parse({
      id: formData.get("id"),
      reason: formData.get("reason"),
      excluded: formData.get("excluded"),
    });
    await runFinanceRpc("admin_finance_set_excluded", {
      p_id: parsed.id,
      p_excluded: parsed.excluded === "true",
      p_reason: parsed.reason,
    });
    return parsed.excluded === "true" ? "Left out of every total." : "Counted in the totals again.";
  }, "Saved.", formData);
}

const financeSettingsSchema = z.object({
  gstRegistered: z.enum(["true", "false"]),
  gstRegisteredFrom: z.union([isoDate, z.literal("")]),
  gstin: z.string().trim().toUpperCase().regex(/^$|^[0-9]{2}[A-Z0-9]{13}$/, "A GSTIN has 15 characters, for example 36ABCDE1234F1Z5."),
  gstRate: z.coerce.number().min(0).max(40),
  gstThreshold: z.coerce.number().positive().max(1_000_000_000),
  gstWarning: z.coerce.number().positive().max(1_000_000_000),
  storeFeePercent: z.coerce.number().min(0).max(50),
  fyStartMonth: z.coerce.number().int().min(1).max(12),
  reason: z.string().trim().min(5, "Give a reason of at least 5 characters for the audit log.").max(500),
}).superRefine((value, ctx) => {
  if (value.gstRegistered === "true" && !value.gstRegisteredFrom) {
    ctx.addIssue({ code: "custom", message: "Turning GST on needs the date your registration started." });
  }
  if (value.gstWarning >= value.gstThreshold) {
    ctx.addIssue({ code: "custom", message: "The early warning must be lower than the GST limit." });
  }
});

export async function updateFinanceSettings(formData: FormData) {
  await guardedAction("/money", async () => {
    const admin = await requireAdmin();
    assertCan(admin, "manageFinance");
    const parsed = financeSettingsSchema.parse({
      gstRegistered: formData.get("gstRegistered") === "true" ? "true" : "false",
      gstRegisteredFrom: formString(formData, "gstRegisteredFrom"),
      gstin: formString(formData, "gstin"),
      gstRate: formData.get("gstRate"),
      gstThreshold: formData.get("gstThreshold"),
      gstWarning: formData.get("gstWarning"),
      storeFeePercent: formData.get("storeFeePercent"),
      fyStartMonth: formData.get("fyStartMonth"),
      reason: formData.get("reason"),
    });
    await runFinanceRpc("admin_finance_update_settings", {
      p_settings: {
        gst_registered: parsed.gstRegistered === "true",
        gst_registered_from: parsed.gstRegisteredFrom,
        gstin: parsed.gstin,
        gst_rate: parsed.gstRate,
        gst_threshold_inr: parsed.gstThreshold,
        gst_warning_inr: parsed.gstWarning,
        store_fee_percent: parsed.storeFeePercent,
        fy_start_month: parsed.fyStartMonth,
      },
      p_reason: parsed.reason,
    });
    return "Money settings saved.";
  }, "Saved.", formData);
}

export async function updateSafetyClock(form: FormData) {
  await guardedAction("/moderation", async () => {
    assertCan(await requireAdmin(), "resolveReports");
    const kind = z.enum(["profile", "message", "email"]).parse(form.get("kind"));
    const action = z.enum(["register", "acknowledge", "restricted", "no_action_required"]).parse(form.get("decision"));
    const reference = uuidSchema.parse(form.get("reference"));
    let receivedAt: string | null = null;
    if (action === "register") {
      const local = z.string().regex(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/).parse(form.get("receivedAt"));
      receivedAt = local + ":00+05:30";
      if (kind !== "email" || !Number.isFinite(Date.parse(receivedAt)) || Date.parse(receivedAt) > Date.now()) {
        throw new UserFacingError("Enter the original receipt time in India, no later than now.");
      }
    } else if (action !== "acknowledge" && (kind !== "email" || form.get("reviewed") !== "yes")) {
      throw new UserFacingError("Confirm the decision in the restricted incident record first.");
    }
    await run("admin_safety_action", {
      p_kind: kind, p_ref: reference, p_action: action, p_received_at: receivedAt,
    });
  }, "Safety queue updated.", form);
}
