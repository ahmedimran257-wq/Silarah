import { createClient } from "@supabase/supabase-js";
import { playOrder, readPlayBuyer } from "./play_buyer.ts";
import { corsHeaders } from "../_shared/cors.ts";
import {
  renderSubscriptionEmail,
  sendBrevoTransactionalEmail,
} from "../_shared/transactional_email.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const REVENUECAT_WEBHOOK_SECRET =
  Deno.env.get("REVENUECAT_WEBHOOK_SECRET")?.trim() ?? "";
const BREVO_API_KEY = Deno.env.get("BREVO_API_KEY") ?? "";
const REVENUECAT_EXPECTED_APP_ID = Deno.env.get("REVENUECAT_EXPECTED_APP_ID") ??
  "";
const REVENUECAT_EXPECTED_ENVIRONMENT =
  Deno.env.get("REVENUECAT_EXPECTED_ENVIRONMENT") ?? "PRODUCTION";
const REVENUECAT_EXPECTED_ENTITLEMENT_ID =
  Deno.env.get("REVENUECAT_EXPECTED_ENTITLEMENT_ID") ?? "";
const REVENUECAT_ALLOWED_PRODUCT_IDS = csvSet(
  Deno.env.get("REVENUECAT_ALLOWED_PRODUCT_IDS"),
);
const REVENUECAT_ALLOWED_STORES = csvSet(
  Deno.env.get("REVENUECAT_ALLOWED_STORES"),
);
// Google Play license testers' purchases arrive as SANDBOX events. During
// pre-launch QA they are accepted only for the Supabase user IDs listed here;
// remove the secret after testing and sandbox events are rejected again.
const REVENUECAT_SANDBOX_TESTER_IDS = csvSet(
  Deno.env.get("REVENUECAT_SANDBOX_TESTER_IDS"),
);

function createAdminClient() {
  return createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY, {
    auth: { autoRefreshToken: false, persistSession: false },
  });
}
const DAY_PASS = "silarah_day_pass:day-pass";
type AdminClient = ReturnType<typeof createAdminClient>;

Deno.serve((req: Request) => handleWebhook(req));

export async function handleWebhook(req: Request, verify = readPlayBuyer) {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (REVENUECAT_WEBHOOK_SECRET.length < 32) {
    console.error("[revenuecat-webhook] Webhook secret is not configured.");
    return new Response("Service Unavailable", { status: 503 });
  }
  const authHeader = req.headers.get("Authorization") ?? "";
  if (authHeader !== `Bearer ${REVENUECAT_WEBHOOK_SECRET}`) {
    console.warn("[revenuecat-webhook] Invalid Authorization token.");
    return new Response("Unauthorized", { status: 401 });
  }

  let payload: RevenueCatWebhookPayload;
  try {
    payload = JSON.parse(await req.text());
  } catch {
    return new Response("Bad Request: invalid JSON", { status: 400 });
  }

  const event = payload.event;
  // A TRANSFER moves purchases between App User IDs. The project transfers
  // only when no subscription is active, so no access changes hands, and
  // the event carries no product or app_user_id to validate. A call pack
  // paid under the old ID is credited to the member it moved to. TEST is the
  // dashboard's "Send test event". Acknowledge both so RevenueCat does not
  // retry them.
  if (event?.type === "TRANSFER") {
    return await handleTransfer(event);
  }
  if (event?.type === "TEST") {
    console.log(`[revenuecat-webhook] Acknowledged ${event.type} event.`);
    return new Response("OK", { status: 200 });
  }
  if (!event || !validRevenueCatEvent(event)) {
    return new Response("Bad Request: missing event", { status: 400 });
  }
  if (
    !REVENUECAT_EXPECTED_APP_ID ||
    !REVENUECAT_EXPECTED_ENTITLEMENT_ID ||
    REVENUECAT_ALLOWED_PRODUCT_IDS.size === 0 ||
    REVENUECAT_ALLOWED_STORES.size === 0
  ) {
    console.error("[revenuecat-webhook] Production allowlist is incomplete.");
    return new Response("Service Unavailable", { status: 503 });
  }
  // Call-minute packs are consumables with NO entitlement (an entitlement
  // would grant Premium forever), so they never reach the subscription path
  // below. Minutes are granted only here, never from the app.
  if (
    typeof event.product_id === "string" && isCallPackProduct(event.product_id)
  ) {
    return await handleCallPackEvent(event);
  }

  const productionValidation = validateProductionRevenueCatEvent(event);
  if (productionValidation != null) {
    console.warn(
      `[revenuecat-webhook] Rejected non-production event: ${productionValidation}`,
    );
    return new Response("Bad Request: event is outside the production app", {
      status: 400,
    });
  }

  const supabaseUserId = event.app_user_id;
  if (
    event.product_id !== DAY_PASS &&
    (!supabaseUserId || !isUuid(supabaseUserId))
  ) {
    console.error("[revenuecat-webhook] Invalid app_user_id in event.");
    return new Response("OK", { status: 200 });
  }

  const supabase = createAdminClient();

  const eventTimestampMs = event.event_timestamp_ms!;
  // RevenueCat has no separate refund event: Play and App Store refunds
  // arrive as a CUSTOMER_SUPPORT cancellation. Record them as refunds so the
  // ledger, notification and email do not promise access until period end.
  //
  // A Play Console refund that removes entitlement arrives instead as an
  // UNSUBSCRIBE cancellation whose transaction already ended, followed by an
  // EXPIRATION. Record it as a revocation: access ends now, and no "access
  // continues" message is sent (the expiration's message covers it).
  const accessAlreadyEnded = event.expiration_at_ms == null ||
    event.expiration_at_ms <= event.event_timestamp_ms!;
  const eventType = event.type !== "CANCELLATION" ||
      event.cancel_reason === "BILLING_ERROR"
    ? event.type
    : event.cancel_reason === "CUSTOMER_SUPPORT"
    ? "REFUND"
    : accessAlreadyEnded
    ? "REVOCATION"
    : event.type;
  // Prepaid access has a hard deadline. Never give it the renewing plans'
  // grace period, included minutes, renewal mail or subscription event clock.
  if (event.product_id === DAY_PASS) {
    if (
      event.store !== "PLAY_STORE" || !event.transaction_id ||
      !playOrder.test(event.transaction_id) ||
      event.environment !== REVENUECAT_EXPECTED_ENVIRONMENT
    ) {
      return new Response("Invalid prepaid receipt", { status: 400 });
    }
    if (
      [
        "INITIAL_PURCHASE",
        "RENEWAL",
        "REFUND_REVERSED",
        "REFUND",
        "REVOCATION",
        "EXPIRATION",
      ].includes(eventType)
    ) {
      const sale = eventType === "INITIAL_PURCHASE" || eventType === "RENEWAL";
      if (
        sale && (event.period_type !== "PREPAID" ||
          !Number.isSafeInteger(event.purchased_at_ms) ||
          !Number.isSafeInteger(event.expiration_at_ms) ||
          event.expiration_at_ms! <= event.purchased_at_ms! ||
          event.expiration_at_ms! - event.purchased_at_ms! > 86400000)
      ) {
        return new Response("Invalid prepaid period", { status: 400 });
      }
      const args = {
        p_transaction: event.transaction_id,
        p_kind: eventType,
        p_event_ms: eventTimestampMs,
        p_purchase_ms: event.purchased_at_ms ?? null,
        p_expiry_ms: event.expiration_at_ms ?? null,
      };
      // Resolve existing receipts first so a refund or expiry never needs
      // Play to be reachable. A new receipt always requires Play evidence.
      const apply = (buyer: string | null, orderMs: number | null) =>
        supabase.rpc("apply_verified_day_pass", {
          ...args,
          p_buyer_hash: buyer,
          p_order_ms: orderMs,
        });
      let receipt = await apply(null, null);
      if (!receipt.error && receipt.data?.status === "verify") {
        try {
          const proof = await verify({
            order: event.transaction_id,
            environment: REVENUECAT_EXPECTED_ENVIRONMENT,
            purchaseMs: event.purchased_at_ms!,
            expiryMs: event.expiration_at_ms ?? null,
            grant: sale || eventType === "REFUND_REVERSED",
            amount: event.price_in_purchased_currency,
            currency: event.currency,
          });
          receipt = await apply(proof.buyer, proof.orderMs);
        } catch {
          return new Response("Play verification pending", { status: 503 });
        }
      }
      if (
        receipt.data?.status === "unmatched" &&
        REVENUECAT_EXPECTED_ENVIRONMENT === "SANDBOX" &&
        event.expiration_at_ms != null && event.expiration_at_ms <= Date.now()
      ) {
        // Old, expired test fixtures were removed before binding existed.
        return new Response("Expired sandbox order");
      }
      if (
        receipt.error || !receipt.data?.owner || !isUuid(receipt.data.owner)
      ) {
        return new Response("Prepaid receipt pending", { status: 500 });
      }
      return (await recordMoney({
        ...event,
        app_user_id: receipt.data.owner,
      })) ?? new Response("OK");
    }
    return new Response("OK");
  }
  await claimAliasedPacks(supabase, event);
  let newStatus: "active" | "none" | "grace";
  let newExpiresAt: string | null = null;

  const expiresAt = event.expiration_at_ms
    ? new Date(event.expiration_at_ms).toISOString()
    : null;
  const graceExpiresAt = event.grace_period_expiration_at_ms
    ? new Date(event.grace_period_expiration_at_ms).toISOString()
    : null;

  switch (eventType) {
    case "INITIAL_PURCHASE":
    case "RENEWAL":
    case "PRODUCT_CHANGE":
    case "UNCANCELLATION":
    case "SUBSCRIPTION_PAUSED":
    case "SUBSCRIPTION_EXTENDED":
    case "REFUND_REVERSED":
      newStatus = "active";
      newExpiresAt = expiresAt;
      break;
    case "CANCELLATION":
      // RevenueCat sends BILLING_ISSUE and a BILLING_ERROR cancellation
      // together. The billing issue carries the authoritative grace expiry;
      // allowing the cancellation to overwrite it can revoke access early.
      if (event.cancel_reason === "BILLING_ERROR") {
        console.log(
          `[revenuecat-webhook] Billing-error cancellation deferred to BILLING_ISSUE for ${supabaseUserId}`,
        );
        return new Response("OK", { status: 200 });
      }
      newStatus = "active";
      newExpiresAt = expiresAt;
      break;
    case "EXPIRATION":
    case "REVOCATION":
      newStatus = "none";
      newExpiresAt = null;
      break;
    case "REFUND":
      // A refund that revoked access ends the transaction at the refund time.
      // One that left access in place keeps it until the paid period ends.
      if (expiresAt && Date.parse(expiresAt) > Date.now()) {
        newStatus = "active";
        newExpiresAt = expiresAt;
      } else {
        newStatus = "none";
        newExpiresAt = null;
      }
      break;
    case "BILLING_ISSUE":
      if (!graceExpiresAt && !expiresAt) {
        return new Response("Bad Request: missing authoritative grace expiry", {
          status: 400,
        });
      }
      newStatus = "grace";
      newExpiresAt = graceExpiresAt ?? expiresAt;
      break;
    default:
      console.log(`[revenuecat-webhook] Unhandled event type: ${event.type}`);
      return new Response("OK", { status: 200 });
  }

  if (newStatus !== "none" && !newExpiresAt) {
    return new Response("Bad Request: missing authoritative expiry", {
      status: 400,
    });
  }

  // Race fix: this RPC locks users.id, compares event_timestamp_ms, writes the
  // subscription state, and records the ledger row atomically. Stale concurrent
  // RevenueCat webhooks cannot overwrite newer state.
  const { data: applyResult, error: applyError } = await supabase.rpc(
    "apply_revenuecat_subscription_and_minutes",
    {
      p_user_id: supabaseUserId,
      p_provider_event_id: event.id,
      p_event_type: eventType,
      p_event_timestamp_ms: eventTimestampMs,
      p_subscription_status: newStatus,
      p_subscription_expires_at: newExpiresAt,
      // A plan change is noted under the NEW plan with the old plan beside
      // it. The old plan is retired once the new plan starts, so
      // it cannot keep Premium alive on its own (for example after the new
      // plan is refunded), yet a booked downgrade keeps the paid period.
      p_product_id: eventType === "PRODUCT_CHANGE" && event.new_product_id
        ? event.new_product_id
        : event.product_id ?? null,
      p_currency: event.currency ?? null,
      p_price: chargedAmount(event),
      p_event_expires_at: expiresAt,
      p_transaction_id: event.transaction_id ?? null,
      p_purchased_at_ms: event.purchased_at_ms ?? null,
      p_replaced_product_id: eventType === "PRODUCT_CHANGE" &&
          event.new_product_id
        ? event.product_id ?? null
        : null,
    },
  );

  if (applyError) {
    console.error(
      `[revenuecat-webhook] Atomic apply failed for ${supabaseUserId}:`,
      applyError.message,
    );
    return new Response("Internal Server Error", { status: 500 });
  }

  // Bookkeeping for the Money page. A failure returns 500 so RevenueCat
  // retries; the apply above and this ledger are idempotent on the event id.
  const moneyFailure = await recordMoney(event);
  if (moneyFailure) return moneyFailure;

  // A plan change is noted, not applied: the new plan's own event starts it
  // (an INITIAL_PURCHASE at once for an upgrade, a RENEWAL under the new plan
  // at the period end for a deferred downgrade) and sends the messages
  // (migration 322).
  if (applyResult?.reason === "plan_change_recorded") {
    console.log(
      `[revenuecat-webhook] Plan change noted for ${supabaseUserId}; it takes effect when the new plan starts.`,
    );
    return new Response("OK", { status: 200 });
  }

  if (
    !applyResult?.applied &&
    !["stale_event", "duplicate_event"].includes(
      String(applyResult?.reason ?? ""),
    )
  ) {
    console.log(
      `[revenuecat-webhook] Ignored event for ${supabaseUserId}: ${
        applyResult?.reason ?? "not_applied"
      }`,
    );
    return new Response("OK", { status: 200 });
  }

  // Duplicate RevenueCat deliveries are expected. Database state and in-app
  // notifications are changed only once, while a failed transactional email
  // remains claimable from the durable outbox on a webhook retry.
  // One plan ending while the member's other plan continues is not an end
  // of Premium; the database skips that email, and the notice goes too.
  if (
    applyResult?.applied &&
    !(eventType === "EXPIRATION" && applyResult?.access_kept === true)
  ) {
    await queueSubscriptionNotification(supabase, supabaseUserId, eventType);
  }

  const emailDedupeKey = applyResult?.email_dedupe_key ??
    `revenuecat:${supabaseUserId}:${eventType}:${eventTimestampMs}`;
  try {
    await deliverSubscriptionEmail(
      supabase,
      emailDedupeKey,
      event,
      eventType,
      expiresAt,
    );
  } catch (error) {
    console.error(
      `[revenuecat-webhook] Transactional email deferred for ${supabaseUserId}:`,
      error instanceof Error ? error.message : "unknown delivery error",
    );
    // RevenueCat retries non-2xx responses. The event ledger prevents a second
    // subscription mutation and the outbox prevents a duplicate email.
    return new Response("Email delivery deferred", { status: 500 });
  }

  console.log(
    `[revenuecat-webhook] Updated user ${supabaseUserId}: ${newStatus} (expires: ${newExpiresAt})`,
  );

  return new Response("OK", { status: 200 });
}

interface RevenueCatEvent {
  id: string;
  type: string;
  app_user_id: string;
  event_timestamp_ms?: number;
  expiration_at_ms?: number;
  grace_period_expiration_at_ms?: number;
  product_id?: string;
  new_product_id?: string | null;
  period_type?: string;
  currency?: string;
  price?: number;
  price_in_purchased_currency?: number;
  store?: string;
  transaction_id?: string;
  original_transaction_id?: string;
  original_app_user_id?: string;
  aliases?: string[];
  app_id?: string;
  environment?: string;
  entitlement_ids?: string[];
  cancel_reason?: string;
  transferred_from?: string[];
  transferred_to?: string[];
  purchased_at_ms?: number;
  tax_percentage?: number;
  commission_percentage?: number;
  country_code?: string;
  offer_code?: string | null;
  renewal_number?: number;
}

// Mirrors public.finance_record_store_event: purchases and renewals with a
// price, cancellations with a negative price (refunds) and reversed refunds.
function movesMoney(event: RevenueCatEvent): boolean {
  const amount = chargedAmount(event);
  if (amount == null || !Number.isFinite(amount) || amount === 0) return false;
  switch (event.type) {
    case "INITIAL_PURCHASE":
    case "RENEWAL":
    case "NON_RENEWING_PURCHASE":
      return amount > 0;
    case "CANCELLATION":
      return amount < 0;
    case "REFUND_REVERSED":
      return true;
    default:
      return false;
  }
}

// The Money page's ledger (migration 348). Only charges, refunds and
// reversed refunds are booked. Returns a 500 response when the row could
// not be written, so RevenueCat delivers the event again.
async function recordMoney(event: RevenueCatEvent): Promise<Response | null> {
  if (!movesMoney(event)) return null;
  const { error } = await createAdminClient().rpc(
    "finance_record_store_event",
    {
      p_event: {
        id: event.id,
        type: event.type,
        app_user_id: event.app_user_id,
        product_id: event.product_id ?? null,
        new_product_id: event.new_product_id ?? null,
        cancel_reason: event.cancel_reason ?? null,
        currency: event.currency ?? null,
        price: event.price ?? null,
        price_in_purchased_currency: event.price_in_purchased_currency ?? null,
        tax_percentage: event.tax_percentage ?? null,
        commission_percentage: event.commission_percentage ?? null,
        store: event.store ?? null,
        environment: event.environment ?? null,
        country_code: event.country_code ?? null,
        period_type: event.period_type ?? null,
        renewal_number: event.renewal_number ?? null,
        offer_code: event.offer_code ?? null,
        transaction_id: event.transaction_id ?? null,
        original_transaction_id: event.original_transaction_id ?? null,
        purchased_at_ms: event.purchased_at_ms ?? null,
        event_timestamp_ms: event.event_timestamp_ms ?? null,
      },
    },
  );
  if (!error) return null;
  console.error(
    "[revenuecat-webhook] Money ledger write failed:",
    error.message,
  );
  return new Response("Internal Server Error", { status: 500 });
}

// `price` is always USD; `currency` names what the member actually paid in.
function chargedAmount(event: RevenueCatEvent): number | null {
  return event.price_in_purchased_currency ?? event.price ?? null;
}

function validRevenueCatEvent(event: RevenueCatEvent): boolean {
  const timestamp = event.event_timestamp_ms;
  const now = Date.now();
  return typeof event.id === "string" &&
    event.id.length >= 8 &&
    event.id.length <= 200 &&
    typeof event.type === "string" &&
    typeof event.app_user_id === "string" &&
    Number.isSafeInteger(timestamp) &&
    timestamp! >= Date.UTC(2018, 0, 1) &&
    timestamp! <= now + 5 * 60 * 1000 &&
    (event.expiration_at_ms == null ||
      Number.isSafeInteger(event.expiration_at_ms)) &&
    (event.grace_period_expiration_at_ms == null ||
      Number.isSafeInteger(event.grace_period_expiration_at_ms)) &&
    // Refund events carry a negative price.
    (event.price == null || Number.isFinite(event.price)) &&
    (event.price_in_purchased_currency == null ||
      Number.isFinite(event.price_in_purchased_currency));
}

function validateProductionRevenueCatEvent(
  event: RevenueCatEvent,
): string | null {
  if (event.app_id !== REVENUECAT_EXPECTED_APP_ID) return "app_id";
  if (
    event.new_product_id === DAY_PASS ||
    (event.product_id === DAY_PASS && event.type === "PRODUCT_CHANGE")
  ) {
    return "prepaid_switch";
  }
  const allowedSandboxTester = event.environment === "SANDBOX" &&
    REVENUECAT_SANDBOX_TESTER_IDS.has(event.app_user_id);
  if (
    event.environment !== REVENUECAT_EXPECTED_ENVIRONMENT &&
    !allowedSandboxTester
  ) {
    return "environment";
  }
  if (
    !Array.isArray(event.entitlement_ids) ||
    !event.entitlement_ids.includes(REVENUECAT_EXPECTED_ENTITLEMENT_ID)
  ) return "entitlement";
  if (
    typeof event.product_id !== "string" ||
    !isAllowedProduct(event.product_id)
  ) return "product";
  if (
    event.new_product_id != null &&
    (typeof event.new_product_id !== "string" ||
      !isAllowedProduct(event.new_product_id))
  ) return "product";
  if (
    typeof event.store !== "string" ||
    !REVENUECAT_ALLOWED_STORES.has(event.store)
  ) return "store";
  if (
    event.product_id !== DAY_PASS && event.original_app_user_id != null &&
    event.original_app_user_id !== event.app_user_id &&
    !event.aliases?.includes(event.app_user_id)
  ) return "original_identity";
  return null;
}

// Google Play subscriptions arrive as "subscriptionId:basePlanId" (for example
// "silarah_monthly:monthly"); the allowlist may name either form. The
// subscription ID must always be allowlisted.
function isAllowedProduct(productId: string): boolean {
  if (productId.split(":")[0] === "silarah_day_pass") {
    return productId === DAY_PASS &&
      REVENUECAT_ALLOWED_PRODUCT_IDS.has(DAY_PASS);
  }
  if (REVENUECAT_ALLOWED_PRODUCT_IDS.has(productId)) return true;
  const subscriptionId = productId.split(":")[0];
  for (const allowed of REVENUECAT_ALLOWED_PRODUCT_IDS) {
    if (allowed.split(":")[0] === subscriptionId) return true;
  }
  return false;
}

function csvSet(value: string | undefined): Set<string> {
  return new Set(
    String(value ?? "")
      .split(",")
      .map((item) => item.trim())
      .filter(Boolean),
  );
}

interface RevenueCatWebhookPayload {
  event?: RevenueCatEvent;
  api_version?: string;
}

async function deliverSubscriptionEmail(
  supabase: AdminClient,
  dedupeKey: string,
  event: RevenueCatEvent,
  eventType: string,
  expiresAt: string | null,
): Promise<void> {
  const { data: claimedRows, error: claimError } = await supabase.rpc(
    "claim_transactional_email",
    { p_dedupe_key: dedupeKey },
  );
  if (claimError) {
    throw new Error(
      `Could not claim transactional email: ${claimError.message}`,
    );
  }

  const claimed = Array.isArray(claimedRows) ? claimedRows[0] : claimedRows;
  if (!claimed) {
    // Already sent, currently being delivered by another invocation, exhausted,
    // or an event from before the outbox migration. All are safe no-op states.
    return;
  }

  try {
    if (!BREVO_API_KEY) {
      throw new Error("BREVO_API_KEY is not configured.");
    }

    const [{ data: user, error: userError }, { data: profile }] = await Promise
      .all([
        supabase
          .from("users")
          .select("email")
          .eq("id", event.app_user_id)
          .single(),
        supabase
          .from("profiles")
          .select("first_name")
          .eq("user_id", event.app_user_id)
          .maybeSingle(),
      ]);

    const emailAddress = user?.email?.toString().trim();
    if (userError || !emailAddress) {
      throw new Error("Verified billing email is unavailable for this user.");
    }

    const firstName = profile?.first_name?.toString().trim() || null;
    const email = renderSubscriptionEmail({
      eventType,
      firstName,
      productId: event.product_id,
      currency: event.currency,
      price: chargedAmount(event),
      expiresAt,
      store: event.store,
      transactionId: event.transaction_id ?? event.original_transaction_id,
    });
    const messageId = await sendBrevoTransactionalEmail({
      apiKey: BREVO_API_KEY,
      to: emailAddress,
      recipientName: firstName,
      email,
      dedupeKey,
    });

    const { error: sentError } = await supabase
      .from("transactional_email_outbox")
      .update({
        status: "sent",
        sent_at: new Date().toISOString(),
        updated_at: new Date().toISOString(),
        provider_message_id: messageId,
        last_error: null,
      })
      .eq("id", claimed.id)
      .eq("status", "sending");
    if (sentError) {
      throw new Error(
        `Could not finalize email delivery: ${sentError.message}`,
      );
    }
  } catch (error) {
    const safeMessage = error instanceof Error
      ? error.message.slice(0, 300)
      : "Unknown transactional email failure";
    await supabase
      .from("transactional_email_outbox")
      .update({
        status: "failed",
        updated_at: new Date().toISOString(),
        last_error: safeMessage,
      })
      .eq("id", claimed.id);
    throw error;
  }
}

async function queueSubscriptionNotification(
  supabase: AdminClient,
  userId: string,
  eventType: string,
): Promise<void> {
  const copy: Record<string, [string, string, string]> = {
    INITIAL_PURCHASE: [
      "subscription_active",
      "Silarah Premium is active",
      "Your membership is ready across your supported devices.",
    ],
    RENEWAL: [
      "subscription_renewed",
      "Your membership renewed",
      "Your Premium access continues without interruption.",
    ],
    PRODUCT_CHANGE: [
      "subscription_updated",
      "Your membership plan changed",
      "Your latest plan is now reflected on your Silarah account.",
    ],
    CANCELLATION: [
      "subscription_cancelled",
      "Renewal cancelled",
      "Premium remains available until the end of your current paid period.",
    ],
    EXPIRATION: [
      "subscription_expired",
      "Your Silarah subscription has ended",
      "You can review membership options whenever you are ready.",
    ],
    REFUND: [
      "subscription_refunded",
      "Membership refund update",
      "Your Premium access was updated after a refund from your payment provider.",
    ],
    BILLING_ISSUE: [
      "billing_issue",
      "Payment issue - action required",
      "Please update your payment method to avoid losing Premium access.",
    ],
  };
  const notification = copy[eventType];
  if (!notification) return;
  const [type, title, body] = notification;
  const { error } = await supabase.rpc("queue_notification", {
    p_user_id: userId,
    p_type: type,
    p_title: title,
    p_body: body,
    p_deep_link: "silarah://subscription",
  });
  if (error) {
    console.error(
      `[revenuecat-webhook] In-app notification failed for ${userId}:`,
      error.message,
    );
  }
}

// Google Play one-time products for call minutes (spec 3). The database
// table private.call_pack_products decides the minutes for each.
export const CALL_PACK_PRODUCT_IDS = new Set([
  "silarah_calls_20",
  "silarah_calls_60",
  "silarah_calls_150",
  "silarah_calls_350",
]);

// Play one-time products with purchase options may be reported as
// "<product>:<purchase option>" (ours is "buy"); the product decides minutes.
export function callPackProductId(productId: string): string {
  return productId.split(":")[0];
}

export function isCallPackProduct(productId: string): boolean {
  return CALL_PACK_PRODUCT_IDS.has(callPackProductId(productId));
}

async function handleCallPackEvent(event: RevenueCatEvent): Promise<Response> {
  if (event.app_id !== REVENUECAT_EXPECTED_APP_ID) {
    return new Response("Bad Request: event is outside the production app", {
      status: 400,
    });
  }
  const allowedSandboxTester = event.environment === "SANDBOX" &&
    REVENUECAT_SANDBOX_TESTER_IDS.has(event.app_user_id);
  if (
    event.environment !== REVENUECAT_EXPECTED_ENVIRONMENT &&
    !allowedSandboxTester
  ) {
    return new Response("Bad Request: event is outside the production app", {
      status: 400,
    });
  }
  if (
    typeof event.store !== "string" ||
    !REVENUECAT_ALLOWED_STORES.has(event.store)
  ) {
    return new Response("Bad Request: event is outside the production app", {
      status: 400,
    });
  }
  if (
    event.original_app_user_id != null &&
    event.original_app_user_id !== event.app_user_id &&
    !event.aliases?.includes(event.app_user_id)
  ) {
    return new Response("Bad Request: event is outside the production app", {
      status: 400,
    });
  }
  if (
    Array.isArray(event.entitlement_ids) && event.entitlement_ids.length > 0
  ) {
    // A pack must never carry an entitlement. Minutes are still credited
    // (the member paid), but staff must remove the attachment in RevenueCat.
    console.error(
      `[revenuecat-webhook] Call pack ${event.product_id} arrived WITH entitlements; detach them in RevenueCat.`,
    );
  }
  const moneyFailure = await recordMoney(event);
  if (moneyFailure) return moneyFailure;

  const supabase = createAdminClient();
  const member = isUuid(event.app_user_id) ? event.app_user_id : null;
  const transactionId = event.transaction_id ?? event.original_transaction_id ??
    "";
  const productId = callPackProductId(event.product_id!);
  const args = {
    p_event_id: event.id,
    p_transaction_id: transactionId,
    p_product_id: productId,
  };

  // The member paid: the minutes are credited, or kept until it is known
  // whose they are (spec 6.3). Never dropped.
  if (event.type === "NON_RENEWING_PURCHASE") {
    if (member) {
      await claimAliasedPacks(supabase, event);
      const { data, error } = await supabase.rpc("call_service_credit_pack", {
        p_user: member,
        ...args,
      });
      if (error) return packFailure("call_service_credit_pack", error.message);
      if (data?.reason !== "unknown_user") {
        if (data?.applied) {
          await notifyPack(
            supabase,
            member,
            "added",
            Number(data.minutes ?? 0),
          );
        }
        return packDone(event, data);
      }
    }
    const { data, error } = await supabase.rpc(
      "call_service_store_unclaimed_pack",
      {
        p_event_id: event.id,
        p_app_user_id: event.app_user_id,
        p_aliases: stringList(event.aliases).concat(
          stringList([event.original_app_user_id]),
        ),
        p_product_id: productId,
        p_transaction_id: transactionId,
        p_store: event.store,
        p_environment: event.environment ?? null,
        p_event_at: new Date(event.event_timestamp_ms!).toISOString(),
        p_reason: member ? "unknown_user" : "not_a_member",
      },
    );
    if (error) {
      return packFailure("call_service_store_unclaimed_pack", error.message);
    }
    if (data?.claimed && data?.credit?.applied) {
      await notifyPack(
        supabase,
        String(data.user_id),
        "added",
        Number(data.credit.minutes ?? 0),
      );
    }
    console.warn(
      `[revenuecat-webhook] Call pack paid by a store account that is not a member: ${
        data?.claimed
          ? "credited through an alias"
          : data?.stored
          ? "kept for staff"
          : data?.reason
      }`,
    );
    return new Response("OK", { status: 200 });
  }

  // A refund applies to the purchase it belongs to, whoever holds it now; a
  // reversal gives the minutes back (spec 6.2).
  let rpcName: string;
  let kind: "removed" | "restored";
  if (event.type === "CANCELLATION") {
    rpcName = "call_service_refund_pack";
    kind = "removed";
  } else if (
    event.type === "REFUND_REVERSED" || event.type === "UNCANCELLATION"
  ) {
    rpcName = "call_service_reverse_pack_refund";
    kind = "restored";
  } else {
    console.log(`[revenuecat-webhook] Ignored ${event.type} for call pack.`);
    return new Response("OK", { status: 200 });
  }
  const { data, error } = await supabase.rpc(rpcName, {
    p_app_user_id: event.app_user_id,
    ...args,
  });
  if (error) return packFailure(rpcName, error.message);
  if (data?.applied && data?.user_id) {
    await notifyPack(
      supabase,
      String(data.user_id),
      kind,
      Number(data.minutes ?? 0),
    );
  }
  return packDone(event, data);
}

// A TRANSFER moved purchases to one member: credit packs paid under the
// IDs it came from.
async function handleTransfer(event: RevenueCatEvent): Promise<Response> {
  const to = stringList(event.transferred_to).filter(isUuid);
  const from = stringList(event.transferred_from);
  if (to.length !== 1 || from.length === 0) {
    console.log("[revenuecat-webhook] Acknowledged TRANSFER event.");
    return new Response("OK", { status: 200 });
  }
  const supabase = createAdminClient();
  const { data, error } = await supabase.rpc(
    "call_service_claim_unclaimed_packs",
    {
      p_user: to[0],
      p_app_ids: from,
      p_source: "transfer",
    },
  );
  if (error) {
    return packFailure("call_service_claim_unclaimed_packs", error.message);
  }
  if (Number(data?.claimed ?? 0) > 0) {
    await notifyPack(supabase, to[0], "added", null);
  }
  console.log(
    `[revenuecat-webhook] TRANSFER: ${
      Number(data?.claimed ?? 0)
    } call pack(s) credited.`,
  );
  return new Response("OK", { status: 200 });
}

// A member's event lists the anonymous IDs their store account had: packs
// paid under those IDs are theirs. Best effort; staff can still credit.
async function claimAliasedPacks(
  supabase: AdminClient,
  event: RevenueCatEvent,
) {
  if (!isUuid(event.app_user_id)) return;
  const ids = stringList(event.aliases)
    .concat(stringList([event.original_app_user_id]))
    .filter((id) => id !== event.app_user_id && !isUuid(id));
  if (ids.length === 0) return;
  const { data, error } = await supabase.rpc(
    "call_service_claim_unclaimed_packs",
    {
      p_user: event.app_user_id,
      p_app_ids: [...new Set(ids)],
      p_source: "alias",
    },
  );
  if (error) {
    console.error(
      "[revenuecat-webhook] Aliased call packs not claimed:",
      error.message,
    );
  } else if (Number(data?.claimed ?? 0) > 0) {
    await notifyPack(supabase, event.app_user_id, "added", null);
  }
}

async function notifyPack(
  supabase: AdminClient,
  userId: string,
  kind: "added" | "removed" | "restored",
  minutes: number | null,
) {
  const count = minutes == null ? null : Math.abs(minutes);
  const copy = {
    added: {
      type: "call_minutes_added",
      title: "Call minutes added",
      body: count == null
        ? "Call minutes you paid for were added to your Silarah call balance."
        : `${count} minutes were added to your Silarah call balance.`,
    },
    removed: {
      type: "call_minutes_refunded",
      title: "Call minutes removed",
      body:
        `${count} call minutes were removed because Google Play refunded your minute pack.`,
    },
    restored: {
      type: "call_minutes_added",
      title: "Call minutes restored",
      body:
        `${count} call minutes were given back because Google Play reversed the refund.`,
    },
  }[kind];
  const { error } = await supabase.rpc("queue_notification", {
    p_user_id: userId,
    p_type: copy.type,
    p_title: copy.title,
    p_body: copy.body,
    p_deep_link: null,
  });
  if (error) {
    console.error(
      "[revenuecat-webhook] Pack notice not queued:",
      error.message,
    );
  }
}

function packFailure(rpcName: string, message: string): Response {
  console.error(`[revenuecat-webhook] ${rpcName} failed:`, message);
  return new Response("Internal Server Error", { status: 500 });
}

function packDone(
  event: RevenueCatEvent,
  data: Record<string, unknown> | null,
): Response {
  console.log(
    `[revenuecat-webhook] Call pack ${event.type}: ${
      data?.applied ? "applied" : data?.reason ?? "not applied"
    }`,
  );
  return new Response("OK", { status: 200 });
}

function stringList(value: unknown): string[] {
  return Array.isArray(value)
    ? value.filter((item): item is string =>
      typeof item === "string" && item.length > 0 && item.length <= 200
    )
    : [];
}

function isUuid(value: string): boolean {
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
    .test(value);
}
