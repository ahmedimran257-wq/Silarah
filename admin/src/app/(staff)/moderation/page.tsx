import { Camera, Eye, Flag, MessageSquareWarning, Phone, SearchCheck, UserRoundSearch } from "lucide-react";
import Link from "next/link";
import { Suspense } from "react";
import { SearchField, SubmitButton } from "@/components/client-ui";
import { EmptyState, NoAccess, PageHeader, StatusPill, formatDateTime } from "@/components/ui";
import { formatCount } from "@/lib/access";
import { requireArea } from "@/lib/auth";
import { discoveryStatus } from "@/lib/discovery";
import { messageReason, reportReason, reportReasonOrder } from "@/lib/labels";
import {
  getDiscoveryEligibility,
  getSafetyClock,
  getMessageReports,
  getReportEditHistory,
  getPhotos,
  getReportsByReason,
  type PhotoRow,
} from "@/lib/operations";
import { updateSafetyClock, holdReportedMessage, resolveMessageReport, resolveReport, reviewPhoto } from "../actions";

export const metadata = { title: "Moderation" };

const tabs = ["reports", "messages", "photos", "discovery"] as const;
type Tab = (typeof tabs)[number];

function riskOf(photo: PhotoRow) {
  if (photo.nsfw_score === null) return { label: "No scan score", tone: "plain" };
  if (Number(photo.nsfw_score) > 0.85) return { label: "Explicit-content flag", tone: "danger" };
  return { label: "Routine review", tone: "info" };
}

export default async function ModerationPage({ searchParams }: { searchParams: Promise<{ tab?: string; q?: string; reason?: string; history?: string }> }) {
  const { admin, allowed } = await requireArea("moderation");
  if (!allowed) return <NoAccess area="Moderation" />;
  const params = await searchParams;
  const c = admin.counts;
  const counts: Record<Tab, number | undefined> = {
    reports: c.openReports ?? 0,
    messages: c.messageReports ?? 0,
    photos: c.pendingPhotos ?? 0,
    discovery: undefined,
  };
  const requested = tabs.find((tab) => tab === params.tab);
  const tab: Tab = requested ?? (tabs.find((key) => (counts[key] ?? 0) > 0) ?? "reports");
  const reason = params.reason && /^[a-z_]{2,40}$/.test(params.reason) ? params.reason : null;
  const returnTo = `/moderation?tab=${tab}${params.q ? `&q=${encodeURIComponent(params.q)}` : ""}${tab === "reports" && reason ? `&reason=${reason}` : ""}`;
  const labels: Record<Tab, string> = {
    reports: "Member reports",
    messages: "Reported messages",
    photos: "Photo review",
    discovery: "Discovery eligibility",
  };

  return (
    <div>
      <PageHeader
        eyebrow="Trust & safety"
        title="Moderation"
        lede={tab === "discovery"
          ? "Check whether a profile can appear in Discover. Each viewer’s filters, blocks and remaining daily views affect which cards appear."
          : "Oldest items first. Opening a decision claims it for 15 minutes so two moderators never act on the same report."}
      />

      <Suspense fallback={<p>Checking urgent reports…</p>}>
        <SafetyWatch returnTo={returnTo} />
      </Suspense>
      <nav className="tabs" aria-label="Moderation queues">
        {tabs.map((key) => (
          <Link key={key} href={`/moderation?tab=${key}`} prefetch={false} className={`tab${key === tab ? " is-active" : ""}`} aria-current={key === tab ? "page" : undefined}>
            {labels[key]}
            {counts[key] ? <span className="nav-count">{formatCount(counts[key]!)}</span> : null}
          </Link>
        ))}
      </nav>

      {tab === "reports" ? <ReportsQueue returnTo={returnTo} reason={reason} /> : null}
      {tab === "messages" ? <MessagesQueue returnTo={returnTo} history={params.history} /> : null}
      {tab === "photos" ? <PhotosQueue returnTo={returnTo} /> : null}
      {tab === "discovery" ? <DiscoveryCheck query={(params.q ?? "").slice(0, 120)} /> : null}
    </div>
  );
}

function Hidden({ returnTo, fields }: { returnTo: string; fields: Record<string, string> }) {
  return (
    <>
      <input type="hidden" name="returnTo" value={returnTo} />
      {Object.entries(fields).map(([name, value]) => <input key={name} type="hidden" name={name} value={value} />)}
    </>
  );
}

function Urgency({ due, reference }: { due: string | null; reference: string }) {
  if (!due) return null;
  return (
    <div role="note">
      <strong className="pill danger">Urgent · {formatDateTime(due)}</strong>
      <p>Assess now. For qualifying complaints, remove or disable access within two hours of the earliest receipt, including email. Verify access and record the decision.</p>
      <span className="mono">{reference}</span>
    </div>
  );
}

async function ReportsQueue({ returnTo, reason }: { returnTo: string; reason: string | null }) {
  const { counts, rows: reports } = await getReportsByReason(reason);
  const total = Object.values(counts).reduce((sum, n) => sum + n, 0);
  const reasons = [
    ...reportReasonOrder.filter((code) => counts[code]),
    ...Object.keys(counts).filter((code) => !reportReasonOrder.includes(code)),
  ];
  return (
    <div className="stack">
      {total > 0 ? (
        <nav className="row" aria-label="Filter reports by reason">
          <Link href="/moderation?tab=reports" prefetch={false} className={`pill ${reason === null ? "gold" : "plain"}`} aria-current={reason === null ? "page" : undefined}>
            All reasons · {formatCount(total)}
          </Link>
          {reasons.map((code) => (
            <Link
              key={code}
              href={`/moderation?tab=reports&reason=${code}`}
              prefetch={false}
              className={`pill ${reason === code ? "gold" : ["intimate_image", "impersonation", "harassing_calls", "underage"].includes(code) ? "danger" : "plain"}`}
              aria-current={reason === code ? "page" : undefined}
            >
              {reportReason(code)} · {formatCount(counts[code] ?? 0)}
            </Link>
          ))}
        </nav>
      ) : null}
      <section className="card">
        {reports.length === 0 ? (
          <EmptyState icon={Flag} title={reason ? `No open ${reportReason(reason).toLowerCase()} reports` : "No open reports"}>
            {reason ? <Link href="/moderation?tab=reports" prefetch={false} className="link">Show every reason</Link> : "Reports members file about a profile appear here, urgent deadlines first."}
          </EmptyState>
        ) : (
          <div className="list">
            {reports.map((report) => (
              <article id={`case-${report.report_id}`} className="list-item" key={report.report_id}>
                <div>
                  <h3>{report.reported_name || "Reported member"} <StatusPill status="pending" label={reportReason(report.reason)} /></h3>
                  <Urgency due={report.due_at} reference={report.report_id} />
                  {report.description ? <p className="quote">{report.description}</p> : <p className="muted">No details were given.</p>}
                  {report.reason === "harassing_calls" || report.calls_to_reporter_90d > 0 ? (
                    <p className={report.unanswered_24h >= 3 ? "notice warn" : "muted"}>
                      <Phone size={14} />
                      <span>
                        This member called the reporter {report.calls_to_reporter_90d} {report.calls_to_reporter_90d === 1 ? "time" : "times"} in 90 days;
                        {" "}{report.unanswered_24h} unanswered in the 24 hours before the report. Times and results are on the review page; audio is never recorded.
                      </span>
                    </p>
                  ) : null}
                  <div className="meta">
                    <span>{formatDateTime(report.created_at)}</span>
                    <span>{report.report_count} open {report.report_count === 1 ? "report" : "reports"} on this member</span>
                    <span className="mono">{report.reported_user_id.slice(0, 8)}</span>
                  </div>
                </div>
                <div className="aside">
                  <Link href={`/users/${report.reported_user_id}?report=${report.report_id}`} prefetch={false} className="btn btn-sm btn-primary">
                    <UserRoundSearch size={14} /> Review profile
                  </Link>
                  <form action={resolveReport}>
                    <Hidden returnTo={returnTo} fields={{ reportId: report.report_id, action: "dismissed" }} />
                    <SubmitButton className="btn btn-sm">Dismiss</SubmitButton>
                  </form>
                  <form action={resolveReport}>
                    <Hidden returnTo={returnTo} fields={{ reportId: report.report_id, action: "actioned" }} />
                    <SubmitButton className="btn btn-sm btn-danger" confirm="Suspend this member's profile?">Suspend profile</SubmitButton>
                  </form>
                </div>
              </article>
            ))}
          </div>
        )}
      </section>
    </div>
  );
}

async function MessagesQueue({ returnTo, history }: { returnTo: string; history?: string }) {
  const reports = await getMessageReports();
  // Never preload evidence. Even a direct link must be in the current pending queue.
  const selected = reports.find((r) => r.report_id === history && (r.edit_count ?? 0) > 0);
  const versions = selected ? await getReportEditHistory(selected.report_id) : [];
  return (
    <section className="card">
      {reports.length === 0 ? (
        <EmptyState icon={MessageSquareWarning} title="No reported messages">When a member reports a chat message, it appears here with the message text.</EmptyState>
      ) : (
        <div className="list">
          {reports.map((report) => (
            <article id={`case-${report.report_id}`} className="list-item" key={report.report_id}>
              <div>
                <h3>{report.reported_name || "Reported sender"} <StatusPill status="pending" label={messageReason(report.reason)} /></h3>
                <Urgency due={report.due_at} reference={report.report_id} />
                {report.on_hold ? <strong>On hold · staff copy</strong> : null}
                <blockquote className="quote" dir="auto">{report.message_content}</blockquote>
                {(report.edit_count ?? 0) > 0 ? (
                  <div>
                    <Link
                      href={`${returnTo}${selected === report ? "" : `&history=${report.report_id}`}#case-${report.report_id}`}
                      prefetch={false}
                      className="btn btn-sm"
                      aria-expanded={selected === report}
                    >
                      {selected === report ? "Hide edit history" : `View edit history (${report.edit_count})`}
                    </Link>
                    {selected === report && (
                      <section aria-label="Previous versions">
                        {versions.length === 0 && <p>History is no longer available. Refresh the queue.</p>}
                        {versions.map((version) => (
                          <div key={version.replaced_at}>
                            <div className="meta">Replaced {formatDateTime(version.replaced_at)}</div>
                            <blockquote className="quote" dir="auto">{version.text}</blockquote>
                          </div>
                        ))}
                      </section>
                    )}
                  </div>
                ) : null}
                {report.description ? <p>{report.description}</p> : null}
                <div className="meta">
                  <span>{formatDateTime(report.created_at)}</span>
                  <span className="mono">message {report.message_id.slice(0, 8)}</span>
                </div>
              </div>
              <div className="aside">
                <Link href={`/users/${report.reported_user_id}`} prefetch={false} className="btn btn-sm">
                  <UserRoundSearch size={14} /> Sender profile
                </Link>
                {!report.on_hold ? (
                  <form action={holdReportedMessage}>
                    <Hidden returnTo={returnTo} fields={{ reportId: report.report_id }} />
                    <SubmitButton className="btn btn-sm" confirm="Hide this message and translations during review?">Hide during review</SubmitButton>
                  </form>
                ) : null}
                <form action={resolveMessageReport}>
                  <Hidden returnTo={returnTo} fields={{ reportId: report.report_id, action: "dismissed" }} />
                  <SubmitButton className="btn btn-sm" confirm={report.on_hold ? "Dismiss and restore this message?" : "Dismiss this message report?"}>{report.on_hold ? "Dismiss and restore" : "Dismiss"}</SubmitButton>
                </form>
                <form action={resolveMessageReport}>
                  <Hidden returnTo={returnTo} fields={{ reportId: report.report_id, action: "actioned" }} />
                  <SubmitButton className="btn btn-sm btn-danger" confirm={report.due_at || report.on_hold ? "Keep this message hidden and restrict messaging for 7 days?" : "Restrict this sender for 7 days?"}>{report.due_at || report.on_hold ? "Hide and restrict 7 days" : "Restrict messaging 7 days"}</SubmitButton>
                </form>
              </div>
            </article>
          ))}
        </div>
      )}
    </section>
  );
}

async function PhotosQueue({ returnTo }: { returnTo: string }) {
  const photos = await getPhotos();
  if (photos.length === 0) {
    return (
      <section className="card">
        <EmptyState icon={Camera} title="No photos pending moderation.">Every uploaded profile photo remains available for staff review; new uploads appear here oldest first.</EmptyState>
      </section>
    );
  }
  const flagged = photos.filter((photo) => Number(photo.nsfw_score ?? 0) > 0.85).length;
  const routine = photos.length - flagged;
  return (
    <div className="stack">
      <div className="notice info">
        <Eye size={16} />
        <span>
          <strong>Photo moderation review.</strong> Every uploaded profile photo remains available for staff review.
          Routine photo reviews: {routine}. Explicit-content flags: {flagged}{flagged > 0 ? ", hidden from members until approved" : ""}. Oldest {photos.length} shown.
          Previews are private links that expire after five minutes; refresh if one stops loading.
        </span>
      </div>
      <div className="photo-grid">
        {photos.map((photo) => {
          const risk = riskOf(photo);
          return (
            <article className="card photo-card" key={photo.photo_id}>
              <div className="photo-frame">
                {photo.preview_url ? (
                  // eslint-disable-next-line @next/next/no-img-element -- short-lived signed URL; the optimiser would cache private images
                  <img src={photo.preview_url} alt={`Profile photo awaiting review for ${photo.name || "member"}`} loading="lazy" decoding="async" />
                ) : (
                  <div className="photo-missing"><Camera size={22} /><span>{photo.preview_error ?? "Preview unavailable"}</span></div>
                )}
                <span className={`pill ${risk.tone}`}>{risk.label}</span>
              </div>
              <div className="card-body">
                <div>
                  <Link href={`/users/${photo.user_id}`} prefetch={false} className="cell-main link">{photo.name || "Member photo"}</Link>
                  <span className="cell-sub">
                    {photo.nsfw_category ?? "Unclassified"} · score {photo.nsfw_score === null ? "—" : Number(photo.nsfw_score).toFixed(2)} · {formatDateTime(photo.created_at)}
                  </span>
                </div>
                <form action={reviewPhoto}>
                  <Hidden returnTo={returnTo} fields={{ photoId: photo.photo_id, decision: "approve" }} />
                  <SubmitButton className="btn btn-primary btn-sm">Approve</SubmitButton>
                </form>
                <details className="disclosure">
                  <summary className="btn btn-sm btn-danger">Reject…</summary>
                  <form action={reviewPhoto} className="popover-form">
                    <Hidden returnTo={returnTo} fields={{ photoId: photo.photo_id, decision: "reject" }} />
                    <label className="field">Reason shown to the member
                      <select name="reason" className="select" required defaultValue="">
                        <option value="" disabled>Choose a reason</option>
                        <option>Face is not clearly visible</option>
                        <option>Photo shows more than one person</option>
                        <option>Photo is not appropriate for a matrimony profile</option>
                        <option>Photo appears to be of someone else</option>
                        <option>Photo contains contact details or text</option>
                      </select>
                    </label>
                    <SubmitButton className="btn btn-sm btn-danger-solid">Confirm rejection</SubmitButton>
                  </form>
                </details>
              </div>
            </article>
          );
        })}
      </div>
    </div>
  );
}

async function DiscoveryCheck({ query }: { query: string }) {
  const profiles = await getDiscoveryEligibility(query);
  const results = profiles.map((profile) => ({ profile, result: discoveryStatus(profile) }));
  const eligible = results.filter(({ result }) => result.status === "visible").length;
  const deleted = results.filter(({ result }) => result.status === "deleted").length;
  return (
    <div className="stack">
      <div className="notice">
        <SearchCheck size={18} aria-hidden />
        <div>
          <strong>Across India by default</strong>
          <p>From Android 1.1.5, all filters are free. Each account can save three searches on the member’s device. If a filter is locked, check the app version before suggesting an update.</p>
          <p>Profile browsing has no daily limit. New suggestions, previously seen profiles and hidden profiles are separate. An approved, active main photo is required even when private. Recent activity affects order. Inactivity alone never pauses a profile.</p>
        </div>
      </div>
      <div className="toolbar">
        <Suspense fallback={null}>
          <SearchField label="Find a profile" placeholder="Name, profile ID or member ID" resetParams={[]} />
        </Suspense>
        <span className="muted">
          {results.length > deleted ? `${eligible} of ${results.length - deleted} eligible` : "No current profiles"}
          {deleted > 0 ? ` · ${deleted} deleted ${deleted === 1 ? "account" : "accounts"} excluded` : ""}
          {" · "}{query.trim() ? "Up to 25 matching records" : "Up to 25 newest records"}
        </span>
      </div>
      <section className="card">
        {profiles.length === 0 ? (
          <EmptyState icon={SearchCheck} title="No profiles found">Check the spelling, or paste a full profile or member ID.</EmptyState>
        ) : (
          <div className="list">
            {results.map(({ profile, result }) => (
              <article className="list-item" key={profile.profile_id}>
                <div>
                  <h3><Link className="link" href={`/users/${profile.user_id}`} prefetch={false}>{profile.member_name || "Unnamed member"}</Link></h3>
                  <div className="meta">
                    <span>{profile.gender}</span>
                    <span>{profile.approved_photo_count} approved {profile.approved_photo_count === 1 ? "photo" : "photos"}</span>
                    <span>joined {formatDateTime(profile.created_at)}</span>
                  </div>
                  <p className="muted">{result.message}</p>
                  {profile.diagnostic_notes.length > 0 ? <p className="faint">{profile.diagnostic_notes.map((note) => note.replaceAll("_", " ")).join(", ")}</p> : null}
                </div>
                <div className="aside"><StatusPill status={result.status} label={result.label} /></div>
              </article>
            ))}
          </div>
        )}
      </section>
    </div>
  );
}

async function SafetyWatch({ returnTo }: { returnTo: string }) {
  const clock = await getSafetyClock().catch(() => null);
  if (!clock) return <p className="notice warn" role="alert">Urgent monitoring unavailable. Check both queues and both mailboxes directly.</p>;
  return (
    <section className="card stack" aria-label="Urgent safety watch">
      <div className="row">
        <strong>Urgent reviews · {clock.open_count}</strong>
        <span className={clock.healthy ? "muted" : "pill danger"}>
          {clock.healthy ? "Last check" : "Check the timer"} · {clock.last_ok ? formatDateTime(clock.last_ok) : "No recent check"}
        </span>
      </div>
      {clock.held && <p className="muted">Standard staff email is on hold. Check the staging delivery log separately.</p>}
      {clock.failed_mail > 0 && <p className="notice warn" role="alert">Urgent mail is delayed. Review open cases now.</p>}
      {clock.open_count > 0 && <p>Acknowledging stops early reminders only. Verify access and record a decision before the deadline.</p>}
      {clock.open_count > clock.cases.length && <p className="notice warn">Showing the earliest {clock.cases.length} deadlines. Check both queues for additional reports.</p>}
      {clock.cases.map(item => (
        <div className="list-item" key={item.kind + item.ref}>
          <div>
            <strong className="pill danger">{item.kind === "email" ? "Mailbox" : item.kind === "profile" ? "Profile" : "Message"} · Due {formatDateTime(item.due_at)}</strong>
            <p>Received {formatDateTime(item.received_at)} · {item.acknowledged_at ? "Acknowledged " + formatDateTime(item.acknowledged_at) : "Needs acknowledgement"}</p>
            <p className="mono" style={{ overflowWrap: "anywhere" }}>{item.ref}</p>
          </div>
          <div className="stack">
            {item.kind !== "email" && <Link className="link" prefetch={false} href={`/moderation?tab=${item.kind === "profile" ? "reports" : "messages"}#case-${item.ref}`}>Review report</Link>}
            {!item.acknowledged_at ? (
              <form action={updateSafetyClock}>
                <Hidden returnTo={returnTo} fields={{ kind: item.kind, reference: item.ref, decision: "acknowledge" }} />
                <button type="submit" className="btn btn-sm btn-primary">Acknowledge</button>
              </form>
            ) : item.kind === "email" ? (
              <form className="stack" action={updateSafetyClock}>
                <Hidden returnTo={returnTo} fields={{ kind: item.kind, reference: item.ref }} />
                <select name="decision" aria-label="Mailbox decision" required defaultValue="">
                  <option value="" disabled>Select decision</option>
                  <option value="restricted">Access restricted</option>
                  <option value="no_action_required">No action required</option>
                </select>
                <label><input required type="checkbox" name="reviewed" value="yes" /> I verified access and recorded the decision.</label>
                <button className="btn btn-sm" type="submit">Close mailbox case</button>
              </form>
            ) : null}
          </div>
        </div>
      ))}
      <details>
        <summary>Log an urgent email</summary>
        <p>Check safety and grievance mail directly. Log the earliest receipt once and keep the reference with the original email. Do not copy evidence here.</p>
        <form action={updateSafetyClock} className="row">
          <Hidden returnTo={returnTo} fields={{ kind: "email", decision: "register", reference: crypto.randomUUID() }} />
          <label>First received in India (IST) <input type="datetime-local" name="receivedAt" required /></label>
          <button type="submit" className="btn btn-sm btn-primary">Start review</button>
        </form>
      </details>
    </section>
  );
}
