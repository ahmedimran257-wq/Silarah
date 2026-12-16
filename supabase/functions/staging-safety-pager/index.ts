// Optional staging trial. Deliver fixed generic notices to enrolled targets.
// This function never reads original reports, staff addresses or queued text.
import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import { isAuthorizedCronRequest } from "../_shared/cron_auth.ts";
import { sendAndroidAlert } from "../_shared/fcm_push.ts";

// Match the one staging project pinned in the database deployment guard.
const stagingRef = "ykmgkrveucslglxvcyss";
export const stagingOrigin = `https://${stagingRef}.supabase.co`;
const subject = "[Silarah Staging] Urgent safety test alert";
const tag = "staging-safety";

export function notice(project: string, to: string, ids: number[]) {
  if (
    project !== stagingOrigin ||
    !/^[a-z0-9._+-]+@gmail\.com$/i.test(to) || !ids.length ||
    !ids.every((id) => Number.isSafeInteger(id) && id > 0)
  ) throw Error("Invalid staging configuration");
  return {
    sender: { name: "Silarah Staging", email: "noreply@mail.silarah.com" },
    to: [{ email: to }],
    subject,
    textContent:
      "A staging safety check needs review. Check the staging moderation queue and its delivery log. This test is separate from live member reports.",
    tags: [tag],
  };
}

// Only return the most recent delivery time. Provider logs include addresses,
// message identifiers and unrelated activity that must stay out of pg_net.
export function lastDelivery(events: unknown, to: string) {
  if (!Array.isArray(events)) throw Error("Missing events");
  let latest = 0;
  for (const event of events) {
    if (
      event?.event !== "delivered" || event.email !== to ||
      event.subject !== subject || typeof event.date !== "string"
    ) continue;
    const time = Date.parse(event.date);
    if (Number.isFinite(time)) latest = Math.max(latest, time);
  }
  return { deliveredAt: latest > 0 ? new Date(latest).toISOString() : null };
}

async function checkDelivery(key: string, to: string) {
  const url = new URL("https://api.brevo.com/v3/smtp/statistics/events");
  url.search = new URLSearchParams({
    tags: tag,
    event: "delivered",
    days: "1",
    limit: "50",
    sort: "desc",
  }).toString();
  try {
    const response = await fetch(url, {
      headers: { "api-key": key, accept: "application/json" },
      signal: AbortSignal.timeout(8000),
      redirect: "error",
    });
    if (!response.ok) {
      await response.body?.cancel();
      return Response.json({ providerStatus: response.status }, {
        status: 502,
      });
    }
    return Response.json(lastDelivery((await response.json()).events, to));
  } catch {
    return new Response(null, { status: 502 });
  }
}

export function phoneNotice() {
  return {
    title: "Silarah Staging",
    body: "Safety test alert. Check the staging moderation queue.",
  };
}

type Client = SupabaseClient;

async function pushBatch(db: Client) {
  const { data, error } = await db.rpc("claim_staging_safety_push");
  if (error) return false;
  if (data === null) return true;
  const batch = data as { token: string; ids: number[] };
  if (
    !batch.token || !Array.isArray(batch.ids) || !batch.ids.length ||
    !batch.ids.every((n) => Number.isSafeInteger(n) && n > 0)
  ) return false;
  if (!(await sendAndroidAlert(batch.token, phoneNotice(), "staging-safety"))) {
    return false;
  }
  const done = await db.rpc("complete_staging_safety_push", {
    p_ids: batch.ids,
  });
  return !done.error;
}

if (import.meta.main) {
  Deno.serve(async (req) => {
    const project = (Deno.env.get("SUPABASE_URL") ?? "").replace(/\/$/, "");
    if (
      req.method !== "POST" ||
      project !== stagingOrigin ||
      !(await isAuthorizedCronRequest(req))
    ) return new Response(null, { status: 403 });
    const key = Deno.env.get("STAGING_SAFETY_BREVO_KEY");
    const to = Deno.env.get("STAGING_SAFETY_INBOX");
    // Read-only probe. Never claim a page or send a message on this path.
    if (req.headers.get("x-staging-delivery-check") === "1") {
      if (!key || !to) return new Response(null, { status: 503 });
      return checkDelivery(key, to);
    }
    const db = createClient(
      project,
      Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
      { auth: { persistSession: false, autoRefreshToken: false } },
    );
    const [mail, phone] = await Promise.allSettled([
      sendMail(db, key, to),
      pushBatch(db),
    ]);
    if (
      mail.status !== "fulfilled" || phone.status !== "fulfilled" ||
      !phone.value
    ) {
      return new Response(null, { status: 502 });
    }
    return mail.value;
  });
}

async function sendMail(db: Client, key?: string, to?: string) {
  if (!key || !to) return new Response(null, { status: 503 });
  const { data: ids, error } = await db.rpc("claim_staging_safety_page");
  if (error || !Array.isArray(ids)) {
    return new Response(null, { status: 500 });
  }
  if (!ids.length) return new Response(null, { status: 204 });
  try {
    const res = await fetch("https://api.brevo.com/v3/smtp/email", {
      method: "POST",
      signal: AbortSignal.timeout(10000),
      headers: {
        "api-key": key,
        "content-type": "application/json",
        "accept": "application/json",
      },
      body: JSON.stringify({
        ...notice(stagingOrigin, to, ids),
        headers: { idempotencyKey: "stage-safety-" + ids[0] },
      }),
    });
    await res.body?.cancel();
    if (!res.ok) return new Response(null, { status: 502 });
    const done = await db.rpc("complete_staging_safety_page", { p_ids: ids });
    return new Response(null, { status: done.error ? 500 : 204 });
  } catch {
    return new Response(null, { status: 502 });
  }
}
