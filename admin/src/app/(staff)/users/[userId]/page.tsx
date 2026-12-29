import { directoryStatus } from "@/lib/discovery";
import { ArrowLeft, BadgeCheck, Camera, Flag, Gift, Phone, ShieldAlert, UserRoundSearch } from "lucide-react";
import Link from "next/link";
import { notFound } from "next/navigation";
import { SubmitButton } from "@/components/client-ui";
import { MemberCallHistoryTable, MemberCallWalletCard } from "@/components/member-calls";
import { EmptyState, NoAccess, PageHeader, StatusPill, formatDate, formatDateTime, relativeTime } from "@/components/ui";
import { can, canAccess } from "@/lib/access";
import { requireArea } from "@/lib/auth";
import { callResult, reportReason, talkTime } from "@/lib/labels";
import { getMemberAccountState, getMemberCallHistory, getMemberCallWallet, getMemberNotes, getMemberReview, getReportCallContext, type MemberAccountState, type MemberCallRow, type MemberCallWallet, type MemberNote, type MemberReview, type MemberReviewPhoto, type ReportCallContext } from "@/lib/operations";
import { accountAction, addMemberNote, cancelAccountDeletion, grantTestPremium, removeGuardianLink, removeMemberPhoto, setPhotoSafetyHold, resolveReport, revokeTestPremium, scheduleAccountDeletion, sendMemberMessage, signOutMemberEverywhere } from "../../actions";

export const metadata = { title: "Member review" };

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function words(value: string | null | undefined) {
  return value ? value.replaceAll("_", " ") : null;
}

function photoState(photo: MemberReviewPhoto) {
  if (photo.status === "safety_hold") return { label: "Safety hold", tone: "danger" };
  if (photo.status === "rejected") return { label: "Rejected", tone: "danger" };
  if (Number(photo.nsfwScore ?? 0) > 0.85 && !photo.adminApproved) return { label: "Explicit-content flag", tone: "danger" };
  if (photo.adminApproved && photo.nsfwCleared) return { label: "Approved", tone: "ok" };
  return { label: "Pending review", tone: "warn" };
}

function Fact({ label, value }: { label: string; value: React.ReactNode }) {
  if (value === null || value === undefined || value === "") return null;
  return <div><dt>{label}</dt><dd>{value}</dd></div>;
}

function about(review: MemberReview) {
  const yesNo = (value: boolean | null) => (value === null ? null : value ? "Yes" : "No");
  return [
    ["Profession", words(review.profession)],
    ["Work", words(review.employmentStatus)],
    ["Education", words(review.educationLevel)],
    ["Field of study", words(review.fieldOfStudy)],
    ["Sect", words(review.sect)],
    ["Practice", words(review.deenLevel)],
    ["Prays five times", yesNo(review.praysFiveDaily)],
    ["Height", review.heightCm ? `${review.heightCm} cm` : null],
    ["Mother tongue", words(review.motherTongue)],
    ["Languages", review.languages?.length ? review.languages.join(", ") : null],
    ["Previously married", words(review.previouslyMarried)],
    ["Children", review.childrenCount === null ? null : String(review.childrenCount)],
    ["Marriage timeline", words(review.marriageTimeline)],
    ["Profile created by", words(review.profileCreatedBy)],
    ["Guardian", words(review.guardianMode)],
  ] as const;
}

export default async function MemberReviewPage({
  params,
  searchParams,
}: {
  params: Promise<{ userId: string }>;
  searchParams: Promise<{ report?: string }>;
}) {
  const { admin, allowed } = await requireArea("memberReview");
  if (!allowed) return <NoAccess area="Member review" />;
  const { userId } = await params;
  const { report } = await searchParams;
  if (!uuid.test(userId)) notFound();
  const reportId = report && uuid.test(report) ? report : null;

  const viewCalls = can(admin.role, "viewCallHistory");
  const [review, accountState, notes, callWallet, callHistory] = await Promise.all([
    getMemberReview(userId, reportId),
    getMemberAccountState(userId).catch((): MemberAccountState | null => null),
    getMemberNotes(userId).catch((): MemberNote[] | null => null),
    viewCalls ? getMemberCallWallet(userId).catch((): MemberCallWallet | null => null) : Promise.resolve(undefined),
    viewCalls ? getMemberCallHistory(userId).catch((): MemberCallRow[] | null => null) : Promise.resolve(undefined),
  ]);
  if (!review) {
    return (
      <div className="card">
        <EmptyState icon={UserRoundSearch} title="No profile for this member" action={<Link href="/moderation" prefetch={false} className="btn">Back to moderation</Link>}>
          The account may have been deleted, or it never finished creating a profile.
        </EmptyState>
      </div>
    );
  }

  const activeReport = reportId ? review.reportsAgainst.find((item) => item.id === reportId) ?? null : null;
  // Calls between the two members (times, results, lengths; never audio).
  const callContext: ReportCallContext | null = activeReport
    ? await getReportCallContext(activeReport.id).catch((): ReportCallContext | null => null)
    : null;
  const returnTo = `/users/${review.userId}${reportId ? `?report=${reportId}` : ""}`;
  const status = review.deletedAt ? "pending_deletion" : review.isBanned ? "banned" : review.isShadowbanned ? "shadowbanned"
    : ["suspended", "deactivated"].includes(review.visibility) ? review.visibility
    : !review.onboardingCompleted ? "incomplete" : review.visibility;
  const restricted = review.visibility === "suspended" || review.isShadowbanned || review.isBanned;
  const canBan = can(admin.role, "banAccounts");
  const place = [review.city, review.region, review.countryCode].filter(Boolean).join(", ");
  const facts = about(review);

  return (
    <div className="stack-lg">
      <PageHeader
        eyebrow="Member review"
        title={review.displayName || "Unnamed member"}
        lede={[review.age ? `${review.age} years` : null, words(review.gender), place || null, `joined ${formatDate(review.joinedAt)}`, `active ${relativeTime(review.lastActiveAt)}`].filter(Boolean).join(" · ")}
        actions={
          <Link href={reportId ? "/moderation?tab=reports" : "/users"} prefetch={false} className="btn btn-ghost">
            <ArrowLeft size={15} /> {reportId ? "Back to reports" : "Back to members"}
          </Link>
        }
      />

      {activeReport ? (
        <section className="card">
          <div className="card-head">
            <h2><Flag size={16} /> Report you are checking</h2>
            <StatusPill status={activeReport.status} />
          </div>
          <div className="card-body stack">
            <div className="row">
              <StatusPill status="pending" label={reportReason(activeReport.reason)} />
              <span className="muted">filed {formatDateTime(activeReport.created_at)}</span>
              {activeReport.reporterTrust !== null ? <span className="muted">reporter trust {activeReport.reporterTrust}</span> : null}
            </div>
            {activeReport.description ? <p className="quote">{activeReport.description}</p> : <p className="muted">The reporter gave no details. Judge from the photos and profile below.</p>}
            {activeReport.reason === "harassing_calls" && callContext && callContext.calls.length === 0 ? (
              <p className="notice info"><Phone size={14} /><span>No calls between them in the last 90 days. Older call records are deleted; check the description and the chat.</span></p>
            ) : null}
            {activeReport.reason === "harassing_calls" && callContext === null ? (
              <p className="notice danger"><span>The calls between them could not load. Refresh before deciding.</span></p>
            ) : null}
            {callContext && callContext.calls.length > 0 ? (
              <div className="stack">
                <p className="muted">
                  Calls between them in the last 90 days: this member called the reporter {callContext.reported_called_reporter} times;
                  {" "}{callContext.reported_unanswered_24h} unanswered in the 24 hours before the report. Audio is never recorded.
                </p>
                <div className="table-wrap">
                  <table className="table">
                    <thead><tr><th>When</th><th>From</th><th>Result</th><th>Talk time</th></tr></thead>
                    <tbody>
                      {callContext.calls.slice(0, 30).map((call) => (
                        <tr key={`${call.created_at}-${call.from}`}>
                          <td>{formatDateTime(call.created_at)}</td>
                          <td>{call.from === "reported" ? "This member" : "Reporter"}</td>
                          <td>{callResult(call.status, call.reason)}</td>
                          <td>{talkTime(call.connected_seconds)}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </div>
            ) : null}
            {activeReport.status === "pending" ? (
              <div className="action-row">
                <form action={resolveReport}>
                  <input type="hidden" name="reportId" value={activeReport.id} />
                  <input type="hidden" name="action" value="dismissed" />
                  <input type="hidden" name="returnTo" value="/moderation?tab=reports" />
                  <SubmitButton className="btn">Dismiss report</SubmitButton>
                </form>
                <form action={resolveReport}>
                  <input type="hidden" name="reportId" value={activeReport.id} />
                  <input type="hidden" name="action" value="actioned" />
                  <input type="hidden" name="returnTo" value="/moderation?tab=reports" />
                  <SubmitButton className="btn btn-danger" confirm="Suspend this member's profile? It is hidden until restored.">Suspend profile</SubmitButton>
                </form>
              </div>
            ) : <p className="muted">This report has already been decided.</p>}
          </div>
        </section>
      ) : null}

      <div className="row">
        <StatusPill {...directoryStatus(status)} />
        {review.hasVerificationBadge ? <span className="pill ok"><BadgeCheck size={12} /> Photo verified</span> : <span className="pill plain">Not photo verified</span>}
        <StatusPill status={review.subscriptionStatus || "none"} label={!review.subscriptionStatus || review.subscriptionStatus === "none" ? "Free" : undefined} />
        <span className="pill plain">{review.completenessScore ?? 0}% complete</span>
        {canAccess(admin.role, "moderation") ? (
          <Link className="btn btn-sm" href={`/moderation?tab=discovery&q=${review.userId}`} prefetch={false}>
            <UserRoundSearch size={14} /> Check Discovery
          </Link>
        ) : null}
        {review.approvedAt ? <span className="pill plain">approved {formatDate(review.approvedAt)}</span> : <span className="pill warn">Not approved for Discover</span>}
        {review.deletedAt ? <span className="pill danger">Deletion requested {formatDate(review.deletedAt)}</span> : null}
        {review.suspendedReason ? <span className="pill danger">Suspended: {review.suspendedReason}</span> : null}
      </div>

      <div className="split">
        <section className="card">
          <div className="card-head">
            <h2><Camera size={16} /> Photos</h2>
            <span className="muted">{review.photos.length} uploaded · main photo first</span>
          </div>
          <div className="card-body stack">
            {review.previewError ? <p className="notice danger"><span>{review.previewError}</span></p> : null}
            {review.photos.length === 0 ? (
              <EmptyState icon={Camera} title="No photos uploaded">A profile without photos cannot appear in Discover.</EmptyState>
            ) : (
              <div className="photo-grid review-photos">
                {review.photos.map((photo, index) => {
                  const state = photoState(photo);
                  return (
                    <figure className="evidence" key={photo.id}>
                      {photo.previewUrl ? (
                        <a href={photo.previewUrl} target="_blank" rel="noreferrer" className="photo-frame" aria-label="Open photo at full size">
                          {/* eslint-disable-next-line @next/next/no-img-element -- private signed URL, never cached by the optimiser */}
                          <img src={photo.previewUrl} alt={`Photo ${index + 1} of ${review.displayName}`} loading="lazy" decoding="async" />
                          <span className={`pill ${state.tone}`}>{state.label}</span>
                        </a>
                      ) : (
                        <div className="photo-frame"><div className="photo-missing"><Camera size={20} /><span>Preview unavailable</span></div></div>
                      )}
                      <figcaption className="cell-sub">
                        {index === 0 ? "Main photo · " : ""}uploaded {formatDate(photo.createdAt)}
                        {photo.nsfwScore !== null ? ` · scan ${Number(photo.nsfwScore).toFixed(2)}` : ""}
                        {photo.moderationReason ? ` · ${photo.moderationReason}` : ""}
                      </figcaption>
                      {can(admin.role, "removePhotos") && (photo.status === "safety_hold" ||
                        (photo.status === "active" && photo.adminApproved && photo.nsfwCleared && photo.moderationStatus === "approved")) ? (
                        <details className="disclosure">
                          <summary className="link">{photo.status === "safety_hold" ? "Release safety hold" : "Hide during review"}</summary>
                          <form action={setPhotoSafetyHold} className="stack">
                            <input type="hidden" name="photoId" value={photo.id} />
                            <input type="hidden" name="mode" value={photo.status === "safety_hold" ? "release" : "hold"} />
                            <input type="hidden" name="returnTo" value={returnTo} />
                            <label className="field">Case reference or reason
                              <input name="reason" className="input" required minLength={6} maxLength={500} />
                            </label>
                            <p className="muted">The file is retained. Existing links may work until expiry. Hiding the main photo affects discovery and verification.</p>
                            <SubmitButton className="btn btn-danger" confirm={photo.status === "safety_hold" ? "Allow access again under the member’s privacy settings?" : "Stop new access to this photo?"}>
                              {photo.status === "safety_hold" ? "Restore photo" : "Hide photo"}
                            </SubmitButton>
                          </form>
                        </details>
                      ) : null}
                      {can(admin.role, "removePhotos") && photo.status !== "deletion_pending" ? (
                        <details className="disclosure">
                          <summary className="link">Remove photo</summary>
                          <form action={removeMemberPhoto} className="stack">
                            <input type="hidden" name="photoId" value={photo.id} />
                            <input type="hidden" name="returnTo" value={returnTo} />
                            <label className="field">Reason for the audit log
                              <input name="reason" className="input" required minLength={6} maxLength={500} placeholder="e.g. Reported as another person&apos;s photo" />
                            </label>
                            <SubmitButton className="btn btn-danger" confirm="Remove this photo? The file is deleted and the member is told.">Remove photo</SubmitButton>
                          </form>
                        </details>
                      ) : null}
                    </figure>
                  );
                })}
              </div>
            )}
          </div>
        </section>

        <div className="stack">
          <section className="card">
            <div className="card-head"><h2>About</h2></div>
            <div className="card-body stack">
              {review.bio ? <p className="quote">{review.bio}</p> : <p className="muted">No bio written.</p>}
              <dl className="kv">
                {facts.map(([label, value]) => <Fact key={label} label={label} value={value} />)}
              </dl>
              {review.interests?.length ? <p className="muted">Interests: {review.interests.join(", ")}</p> : null}
              <p className="faint">Name shown as members see it. Use Reveal identity in the member directory if you need the full name or email; that read is audited separately.</p>
            </div>
          </section>

          <section className="card">
            <div className="card-head">
              <h2><ShieldAlert size={16} /> Safety history</h2>
            </div>
            <div className="card-body stack">
              <dl className="kv">
                <Fact label="Reports against" value={`${review.reportCounts.total} (${review.reportCounts.pending} open)`} />
                <Fact label="Message reports" value={`${review.reportCounts.messageReports} (${review.reportCounts.messageReportsPending} open)`} />
                <Fact label="Reports they filed" value={String(review.reportCounts.filedByMember)} />
              </dl>
              {review.reportsAgainst.length > 0 ? (
                <div className="list">
                  {review.reportsAgainst.map((item) => (
                    <div className="list-item" key={item.id}>
                      <div>
                        <h3>{reportReason(item.reason)} <StatusPill status={item.status} /></h3>
                        {item.description ? <p className="muted">{item.description}</p> : null}
                        <div className="meta"><span>{formatDateTime(item.created_at)}</span>{item.id === reportId ? <span className="pill gold plain">this report</span> : null}</div>
                      </div>
                    </div>
                  ))}
                </div>
              ) : null}
            </div>
          </section>

          {callWallet !== undefined ? <MemberCallWalletCard wallet={callWallet} userId={review.userId} /> : null}

          {callHistory !== undefined ? (
            <section className="card">
              <div className="card-head"><h2><Phone size={16} /> Calls</h2><span className="muted">Newest 100 · times and results only, never audio</span></div>
              <div className="card-body">
                <MemberCallHistoryTable history={callHistory ? callHistory.slice(0, 10) : null} />
                {callHistory && callHistory.length > 10 ? (
                  <p className="faint"><Link href={`/calls?tab=member&member=${review.userId}`} prefetch={false} className="link">All {callHistory.length} calls on the Calls page</Link></p>
                ) : null}
              </div>
            </section>
          ) : null}

          {accountState ? (
            <section className="card">
              <div className="card-head"><h2>Account and Premium</h2></div>
              <div className="card-body stack">
                <dl className="kv">
                  <Fact label="Account" value={accountState.deletionStatus === "pending_deletion"
                    ? `Deletion pending · purge ${formatDate(accountState.purgeAfter)}`
                    : accountState.deletionStatus === "purged" ? "Deleted" : "Active"} />
                  <Fact label="Deletion reason" value={accountState.deletionReason} />
                  <Fact label="Paid Premium" value={accountState.paidStatus && accountState.paidStatus !== "none"
                    ? `${accountState.paidStatus === "day_pass" ? "24-hour pass" : words(accountState.paidStatus)}${accountState.paidUntil ? ` until ${formatDateTime(accountState.paidUntil)}` : ""}`
                    : "None"} />
                  <Fact label="Complimentary Premium" value={accountState.testPremiumUntil ? `Until ${formatDateTime(accountState.testPremiumUntil)}` : "None"} />
                </dl>

                {can(admin.role, "grantTestPremium") && accountState.deletionStatus === "active" && !review.isBanned ? (
                  <section className="premium-gift" aria-labelledby="premium-gift-title">
                    <div className="premium-gift-heading">
                      <Gift aria-hidden="true" size={20} />
                      <h3 id="premium-gift-title">Gift Premium access</h3>
                    </div>
                    <p id="premium-gift-help">
                      {accountState.testPremiumUntil
                        ? "Replacing this gift starts the selected duration today. It can shorten the current gift."
                        : "Choose how long this member gets Premium at no charge."}
                      {" "}The member receives a notification. Google Play billing stays unchanged.
                    </p>
                    <div className="premium-gift-actions">
                      <form action={grantTestPremium} className="action-row">
                        <input type="hidden" name="userId" value={review.userId} />
                        <input type="hidden" name="returnTo" value={returnTo} />
                        <label htmlFor="premium-gift-days">Duration</label>
                        <select id="premium-gift-days" aria-describedby="premium-gift-help" name="days" className="select" defaultValue="7">
                          {[1, 2, 3, 4, 5, 6, 7].map((days) => <option key={days} value={days}>{days} {days === 1 ? "day" : "days"}</option>)}
                        </select>
                        <SubmitButton className="btn btn-primary" confirm={accountState.testPremiumUntil ? "Replace the current gift and start the selected duration now?" : "Give this member complimentary Premium and notify them?"}>
                          {accountState.testPremiumUntil ? "Replace gift" : "Give Premium"}
                        </SubmitButton>
                      </form>
                      {accountState.testPremiumUntil ? (
                        <form action={revokeTestPremium}>
                          <input type="hidden" name="userId" value={review.userId} />
                          <input type="hidden" name="returnTo" value={returnTo} />
                          <SubmitButton className="btn btn-danger" confirm="End this gift now? Any paid subscription stays unchanged.">End gift</SubmitButton>
                        </form>
                      ) : null}
                    </div>
                  </section>
                ) : null}

                {can(admin.role, "removeGuardian") && review.guardianMode && review.guardianMode !== "none" ? (
                  <details className="disclosure">
                    <summary className="link">Remove guardian link</summary>
                    <form action={removeGuardianLink} className="stack">
                      <input type="hidden" name="userId" value={review.userId} />
                      <input type="hidden" name="returnTo" value={returnTo} />
                      <label className="field">Reason for the audit log
                        <input name="reason" className="input" required minLength={6} maxLength={500} placeholder="e.g. Member asked us to remove the guardian" />
                      </label>
                      <SubmitButton className="btn" confirm="Remove this guardian's access to the member?">Remove guardian link</SubmitButton>
                    </form>
                  </details>
                ) : null}

                {can(admin.role, "manageDeletions") ? (
                  accountState.deletionStatus === "active" ? (
                    <details className="disclosure">
                      <summary className="link">Delete this account</summary>
                      <form action={scheduleAccountDeletion} className="stack">
                        <input type="hidden" name="userId" value={review.userId} />
                        <input type="hidden" name="returnTo" value={returnTo} />
                        <p className="muted">Use this only for a verified request from the member, or a legal requirement. The member is emailed, the profile is hidden at once, and the purge runs after 30 days unless you delete now.</p>
                        <label className="field">Reason for the audit log
                          <input name="reason" className="input" minLength={6} maxLength={500} required placeholder="e.g. Verified email request from the member" />
                        </label>
                        <div className="action-row">
                          <SubmitButton className="btn" name="immediate" value="false" confirm="Schedule this account for deletion in 30 days?">Schedule deletion</SubmitButton>
                          <SubmitButton className="btn btn-danger" name="immediate" value="true" confirm="Delete this account now? This cannot be undone.">Delete now</SubmitButton>
                        </div>
                      </form>
                    </details>
                  ) : accountState.deletionStatus === "pending_deletion" && accountState.canCancelDeletion ? (
                    <form action={cancelAccountDeletion} className="stack">
                      <input type="hidden" name="userId" value={review.userId} />
                      <input type="hidden" name="returnTo" value={returnTo} />
                      <label className="field">Reason for cancelling the deletion
                        <input name="reason" className="input" minLength={6} maxLength={500} required placeholder="e.g. Member asked by email to keep the account" />
                      </label>
                      <div className="action-row"><SubmitButton className="btn">Cancel deletion</SubmitButton></div>
                    </form>
                  ) : accountState.deletionStatus === "pending_deletion" ? (
                    <p className="faint">The purge has started, so this deletion can no longer be cancelled.</p>
                  ) : null
                ) : null}
              </div>
            </section>
          ) : null}

          <section className="card">
            <div className="card-head"><h2>Message this member</h2></div>
            <div className="card-body">
              <form action={sendMemberMessage} className="stack">
                <input type="hidden" name="userId" value={review.userId} />
                <input type="hidden" name="returnTo" value={returnTo} />
                <label className="field">Title
                  <input name="title" className="input" required maxLength={80} placeholder="e.g. Please update your main photo" />
                </label>
                <label className="field">Message (arrives as an app notification)
                  <textarea name="body" className="textarea" required minLength={10} maxLength={300} rows={3} />
                </label>
                <label className="field">Opens
                  <select name="link" className="select" defaultValue="">
                    <option value="">Notifications only</option>
                    <option value="silarah://photos">Photos</option>
                    <option value="silarah://complete-profile">Edit profile</option>
                    <option value="silarah://verify">Photo check</option>
                    <option value="silarah://profile">Profile</option>
                    <option value="silarah://help-support">Help</option>
                    <option value="silarah://subscription">Plans</option>
                  </select>
                </label>
                <div className="form-actions"><SubmitButton className="btn btn-primary">Send message</SubmitButton></div>
              </form>
            </div>
          </section>

          <section className="card">
            <div className="card-head"><h2>Staff notes</h2><span className="muted">Private to staff</span></div>
            <div className="card-body stack">
              {notes === null ? <p className="notice danger"><span>Notes could not load.</span></p> : notes.length === 0 ? (
                <p className="faint">No notes yet.</p>
              ) : (
                <div className="list">
                  {notes.map((note) => (
                    <div className="list-item" key={note.id}>
                      <div>
                        <p>{note.body}</p>
                        <div className="meta"><span>{formatDateTime(note.createdAt)}</span><span>{note.author ?? "Staff"}{note.authorRole ? ` · ${note.authorRole.replaceAll("_", " ")}` : ""}</span></div>
                      </div>
                    </div>
                  ))}
                </div>
              )}
              <form action={addMemberNote} className="stack">
                <input type="hidden" name="userId" value={review.userId} />
                <input type="hidden" name="returnTo" value={returnTo} />
                <label className="field">Add a note
                  <textarea name="body" className="textarea" required minLength={3} maxLength={2000} rows={2} placeholder="What happened and what you did" />
                </label>
                <div className="form-actions"><SubmitButton className="btn">Save note</SubmitButton></div>
              </form>
            </div>
          </section>

          {can(admin.role, "moderateAccounts") && (!review.isBanned || canBan) ? (
            <section className="card">
              <div className="card-head"><h2>Account actions</h2></div>
              <div className="card-body stack">
                <form action={accountAction} className="action-row">
                  <input type="hidden" name="userId" value={review.userId} />
                  <input type="hidden" name="returnTo" value={returnTo} />
                  <input type="hidden" name="action" value={restricted ? "restore" : "suspend"} />
                  <SubmitButton className="btn" confirm={restricted ? undefined : "Suspend this member? Their profile is hidden until restored."}>
                    {review.isShadowbanned ? "Remove shadowban" : restricted ? "Restore account" : "Suspend account"}
                  </SubmitButton>
                </form>
                {canBan && !review.isBanned ? (
                  <form action={accountAction} className="stack">
                    <input type="hidden" name="userId" value={review.userId} />
                    <input type="hidden" name="returnTo" value={returnTo} />
                    <label className="field">Reason for the audit log
                      <input name="reason" className="input" minLength={6} required placeholder="e.g. Photos belong to another person" />
                    </label>
                    <div className="action-row">
                      {!review.isShadowbanned ? <SubmitButton className="btn" name="action" value="shadowban">Shadowban</SubmitButton> : null}
                      <SubmitButton className="btn btn-danger" name="action" value="ban" confirm="Ban this member permanently?">Ban</SubmitButton>
                    </div>
                  </form>
                ) : null}
                <details className="disclosure">
                  <summary className="link">Sign out of every device</summary>
                  <form action={signOutMemberEverywhere} className="stack">
                    <input type="hidden" name="userId" value={review.userId} />
                    <input type="hidden" name="returnTo" value={returnTo} />
                    <p className="muted">For a lost phone or an account someone else got into. The member must sign in again on every phone; nothing else changes.</p>
                    <label className="field">Reason for the audit log
                      <input name="reason" className="input" minLength={6} maxLength={500} required placeholder="e.g. Member reported a stolen phone, ticket 1234" />
                    </label>
                    <SubmitButton className="btn" confirm="Sign this member out of every device?">Sign out everywhere</SubmitButton>
                  </form>
                </details>
                <p className="faint">Masked email {review.email ?? "—"} · member ID <span className="mono">{review.userId}</span></p>
              </div>
            </section>
          ) : null}
        </div>
      </div>
    </div>
  );
}
