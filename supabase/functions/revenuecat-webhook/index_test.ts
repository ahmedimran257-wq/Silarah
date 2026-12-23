// Drives the real webhook handler with synthetic RevenueCat deliveries and a
// fake Supabase/Brevo backend. Nothing is deployed and no provider is
// contacted; every value below is a fixture.
import { assert, assertEquals } from "@std/assert";

const SECRET = "fixture-only-revenuecat-secret-of-40-chars";
const MEMBER = "6f1c2d3e-4b5a-4c6d-8e7f-9a0b1c2d3e4f";
const SUPABASE = "https://billing-webhook.example.invalid";
const ENV: Record<string, string> = {
  SUPABASE_URL: SUPABASE,
  SUPABASE_SERVICE_ROLE_KEY: "fixture-only-service-key",
  REVENUECAT_WEBHOOK_SECRET: SECRET,
  BREVO_API_KEY: "fixture-only-brevo-key",
  REVENUECAT_EXPECTED_APP_ID: "app_fixture",
  REVENUECAT_EXPECTED_ENVIRONMENT: "PRODUCTION",
  REVENUECAT_EXPECTED_ENTITLEMENT_ID: "premium",
  REVENUECAT_ALLOWED_PRODUCT_IDS:
    "silarah_monthly,silarah_three_month,silarah_day_pass:day-pass",
  REVENUECAT_ALLOWED_STORES: "PLAY_STORE",
};

type Handler = (req: Request) => Promise<Response>;

// The module reads its configuration once at load, then calls Deno.serve.
async function loadHandler(): Promise<Handler> {
  const saved = Object.keys(ENV).map((name) => [name, Deno.env.get(name)]);
  const savedTesters = Deno.env.get("REVENUECAT_SANDBOX_TESTER_IDS");
  const serve = Object.getOwnPropertyDescriptor(Deno, "serve")!;
  let handler: Handler | undefined;
  try {
    for (const [name, value] of Object.entries(ENV)) Deno.env.set(name, value);
    Deno.env.delete("REVENUECAT_SANDBOX_TESTER_IDS");
    Object.defineProperty(Deno, "serve", {
      configurable: true,
      value: (h: Handler) => {
        handler = h;
        return {};
      },
    });
    const mod = await import("./index.ts");
    assert(handler);
    handler = (req) =>
      mod.handleWebhook(req, (claim) => {
        if (claim.order.endsWith("99999")) {
          return Promise.reject(Error("Play unavailable"));
        }
        return Promise.resolve({
          buyer: "A".repeat(43) + "=",
          orderMs: claim.purchaseMs,
        });
      });
  } finally {
    Object.defineProperty(Deno, "serve", serve);
    for (const [name, value] of saved) {
      if (value == null) Deno.env.delete(name!);
      else Deno.env.set(name!, value);
    }
    if (savedTesters != null) {
      Deno.env.set("REVENUECAT_SANDBOX_TESTER_IDS", savedTesters);
    }
  }
  assert(handler, "the webhook registered a handler");
  return handler;
}

const handler = await loadHandler();

interface Backend {
  applyResult: Record<string, unknown> | null;
  applyError: boolean;
  claimRows: unknown[];
  brevoStatus: number;
  rpcCalls: { fn: string; body: Record<string, unknown> }[];
  brevoCalls: number;
  outboxUpdates: Record<string, unknown>[];
  callResult: Record<string, unknown>;
  financeError: boolean;
}

function backend(overrides: Partial<Backend> = {}): Backend {
  return {
    applyResult: { applied: true, reason: "applied", email_dedupe_key: "k" },
    applyError: false,
    claimRows: [],
    brevoStatus: 201,
    rpcCalls: [],
    brevoCalls: 0,
    outboxUpdates: [],
    callResult: { applied: true, minutes: 20 },
    financeError: false,
    ...overrides,
  };
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });

async function deliver(
  db: Backend,
  body: unknown,
  authorization: string | null = `Bearer ${SECRET}`,
): Promise<Response> {
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (input, init) => {
    const request = new Request(input, init);
    const url = new URL(request.url);
    if (url.origin === "https://api.brevo.com") {
      db.brevoCalls++;
      return json({ messageId: "fixture-message" }, db.brevoStatus);
    }
    assertEquals(url.origin, SUPABASE, "only the fake backend is contacted");
    const rpc = url.pathname.match(/^\/rest\/v1\/rpc\/(.+)$/)?.[1];
    if (rpc) {
      const args = await request.json();
      db.rpcCalls.push({ fn: rpc, body: args });
      if (rpc === "apply_verified_day_pass") {
        if (db.applyError) return json({ message: "fixture failure" }, 500);
        if (!args.p_buyer_hash) return json({ status: "verify" });
        return json({ status: "applied", owner: MEMBER });
      }
      if (rpc === "apply_revenuecat_subscription_and_minutes") {
        return db.applyError
          ? json({ message: "fixture failure", code: "XX000" }, 500)
          : json(db.applyResult);
      }
      if (rpc === "claim_transactional_email") return json(db.claimRows);
      if (rpc === "finance_record_store_event" && db.financeError) {
        return json({ message: "fixture failure", code: "XX000" }, 500);
      }
      if (rpc.startsWith("call_service_")) {
        return db.callResult.__error
          ? json({ message: "fixture failure", code: "XX000" }, 500)
          : json(db.callResult);
      }
      return json(null);
    }
    if (url.pathname === "/rest/v1/users") {
      return json({ email: "member@example.invalid" });
    }
    if (url.pathname === "/rest/v1/profiles") {
      return json({ first_name: "Fixture" });
    }
    if (url.pathname === "/rest/v1/transactional_email_outbox") {
      db.outboxUpdates.push(await request.json());
      return json([]);
    }
    throw new Error(`unexpected request ${request.method} ${url.pathname}`);
  };
  try {
    const headers: Record<string, string> = {
      "content-type": "application/json",
    };
    if (authorization != null) headers.authorization = authorization;
    return await handler(
      new Request("https://edge.example.invalid/revenuecat-webhook", {
        method: "POST",
        headers,
        body: typeof body === "string" ? body : JSON.stringify(body),
      }),
    );
  } finally {
    globalThis.fetch = originalFetch;
  }
}

const DAY = 24 * 60 * 60 * 1000;
let sequence = 0;

function event(overrides: Record<string, unknown> = {}) {
  const now = Date.now();
  return {
    event: {
      id: `fixture-event-${++sequence}`,
      type: "INITIAL_PURCHASE",
      app_user_id: MEMBER,
      original_app_user_id: MEMBER,
      event_timestamp_ms: now - 1000,
      expiration_at_ms: now + 30 * DAY,
      product_id: "silarah_monthly:monthly",
      app_id: "app_fixture",
      environment: "PRODUCTION",
      entitlement_ids: ["premium"],
      store: "PLAY_STORE",
      currency: "INR",
      price: 3.15,
      price_in_purchased_currency: 299,
      ...overrides,
    },
  };
}

const applyCall = (db: Backend) =>
  db.rpcCalls.find((call) =>
    call.fn === "apply_revenuecat_subscription_and_minutes"
  )
    ?.body;
const notified = (db: Backend) =>
  db.rpcCalls.some((call) => call.fn === "queue_notification");

Deno.test("records what the member paid, not the USD equivalent", async () => {
  const db = backend();
  const response = await deliver(db, event());
  assertEquals(response.status, 200);
  assertEquals(applyCall(db)?.p_price, 299);
  assertEquals(applyCall(db)?.p_currency, "INR");
});

Deno.test("only RevenueCat's exact secret is accepted", async () => {
  for (
    const authorization of [
      null,
      "",
      SECRET,
      `bearer ${SECRET}`,
      `Bearer ${SECRET.slice(0, -1)}`,
      `Bearer ${SECRET}x`,
      "Bearer ",
    ]
  ) {
    const db = backend();
    const response = await deliver(db, event(), authorization);
    assertEquals(
      response.status,
      401,
      `rejects ${JSON.stringify(authorization)}`,
    );
    assertEquals(db.rpcCalls.length, 0);
  }
});

Deno.test("a forged transfer or test event without the secret is refused", async () => {
  for (const type of ["TRANSFER", "TEST"]) {
    const db = backend();
    const response = await deliver(db, { event: { type } }, null);
    assertEquals(response.status, 401);
    assertEquals(db.rpcCalls.length, 0);
  }
});

Deno.test("authenticated transfer and test events are acknowledged without change", async () => {
  for (const type of ["TRANSFER", "TEST"]) {
    const db = backend();
    const response = await deliver(db, { event: { type } });
    assertEquals(response.status, 200);
    assertEquals(db.rpcCalls.length, 0);
  }
});

Deno.test("malformed deliveries are rejected before any database work", async () => {
  for (
    const body of [
      "not json",
      {},
      { event: { type: "RENEWAL" } },
      event({ id: "short" }),
      event({ event_timestamp_ms: Date.now() + 10 * 60 * 1000 }),
      event({ event_timestamp_ms: "yesterday" }),
      event({ expiration_at_ms: "soon" }),
      event({ price: "free" }),
    ]
  ) {
    const db = backend();
    const response = await deliver(db, body);
    assertEquals(response.status, 400, `rejects ${JSON.stringify(body)}`);
    assertEquals(db.rpcCalls.length, 0);
  }
});

Deno.test("events from outside the production app grant nothing", async () => {
  const cases: Record<string, Record<string, unknown>> = {
    "another app": { app_id: "app_other" },
    "a sandbox purchase": { environment: "SANDBOX" },
    "no Premium entitlement": { entitlement_ids: ["other"] },
    "missing entitlements": { entitlement_ids: undefined },
    "an unlisted product": { product_id: "silarah_lifetime" },
    "a lookalike product": { product_id: "silarah_monthly_x:monthly" },
    "another store": { store: "APP_STORE" },
    "a foreign original identity": {
      original_app_user_id: "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d",
      aliases: [],
    },
  };
  for (const [label, overrides] of Object.entries(cases)) {
    const db = backend();
    const response = await deliver(db, event(overrides));
    assertEquals(response.status, 400, label);
    assertEquals(db.rpcCalls.length, 0, label);
  }
});

Deno.test("an aliased original identity and a base-plan product are accepted", async () => {
  const db = backend();
  const response = await deliver(
    db,
    event({
      original_app_user_id: "$RCAnonymousID:fixture",
      aliases: ["$RCAnonymousID:fixture", MEMBER],
      product_id: "silarah_three_month:three-month",
    }),
  );
  assertEquals(response.status, 200);
  assertEquals(applyCall(db)?.p_product_id, "silarah_three_month:three-month");
});

Deno.test("an anonymous store identity is ignored, never applied", async () => {
  const db = backend();
  const response = await deliver(
    db,
    event({
      app_user_id: "$RCAnonymousID:fixture",
      original_app_user_id: "$RCAnonymousID:fixture",
    }),
  );
  assertEquals(response.status, 200);
  assertEquals(db.rpcCalls.length, 0);
});

Deno.test("a purchase is applied once with its store expiry, notified and emailed", async () => {
  const db = backend({ claimRows: [{ id: "outbox-1" }] });
  const delivery = event();
  const response = await deliver(db, delivery);
  assertEquals(response.status, 200);
  const apply = applyCall(db)!;
  assertEquals(apply.p_user_id, MEMBER);
  assertEquals(apply.p_provider_event_id, delivery.event.id);
  assertEquals(apply.p_event_type, "INITIAL_PURCHASE");
  assertEquals(apply.p_subscription_status, "active");
  assertEquals(
    apply.p_subscription_expires_at,
    new Date(delivery.event.expiration_at_ms).toISOString(),
  );
  assert(notified(db));
  assertEquals(db.brevoCalls, 1);
  assertEquals(db.outboxUpdates.at(-1)?.status, "sent");
});

Deno.test("a database failure returns 500 so RevenueCat retries", async () => {
  const db = backend({ applyError: true });
  const response = await deliver(db, event());
  assertEquals(response.status, 500);
  assert(!notified(db));
});

Deno.test("a duplicate delivery changes nothing and sends nothing twice", async () => {
  const db = backend({
    applyResult: {
      applied: false,
      reason: "duplicate_event",
      email_dedupe_key: "k",
    },
  });
  const response = await deliver(db, event());
  assertEquals(response.status, 200);
  assert(!notified(db));
  assertEquals(db.brevoCalls, 0);
});

Deno.test("an email that cannot be sent is retried, not lost", async () => {
  const db = backend({ claimRows: [{ id: "outbox-1" }], brevoStatus: 500 });
  const response = await deliver(db, event());
  assertEquals(response.status, 500);
  assertEquals(db.outboxUpdates.at(-1)?.status, "failed");
});

Deno.test("a store refund is recorded as a refund", async () => {
  const now = Date.now();
  const db = backend();
  await deliver(
    db,
    event({
      type: "CANCELLATION",
      cancel_reason: "CUSTOMER_SUPPORT",
      expiration_at_ms: now - 1000,
      price: -299,
    }),
  );
  const apply = applyCall(db)!;
  assertEquals(apply.p_event_type, "REFUND");
  assertEquals(apply.p_subscription_status, "none");
});

Deno.test("a billing-error cancellation defers to the billing issue", async () => {
  const db = backend();
  const response = await deliver(
    db,
    event({ type: "CANCELLATION", cancel_reason: "BILLING_ERROR" }),
  );
  assertEquals(response.status, 200);
  assertEquals(db.rpcCalls.length, 0);
});

Deno.test("a billing issue keeps access only until the grace expiry", async () => {
  const grace = Date.now() + 7 * DAY;
  const db = backend();
  await deliver(
    db,
    event({ type: "BILLING_ISSUE", grace_period_expiration_at_ms: grace }),
  );
  const apply = applyCall(db)!;
  assertEquals(apply.p_subscription_status, "grace");
  assertEquals(apply.p_subscription_expires_at, new Date(grace).toISOString());

  const missing = backend();
  const response = await deliver(
    missing,
    event({ type: "BILLING_ISSUE", expiration_at_ms: undefined }),
  );
  assertEquals(response.status, 400);
  assertEquals(missing.rpcCalls.length, 0);
});

Deno.test("access is never granted without an expiry", async () => {
  const db = backend();
  const response = await deliver(
    db,
    event({ type: "RENEWAL", expiration_at_ms: undefined }),
  );
  assertEquals(response.status, 400);
  assertEquals(db.rpcCalls.length, 0);
});

Deno.test("one plan ending while the other continues sends no ended notice", async () => {
  const db = backend({
    applyResult: {
      applied: true,
      reason: "applied",
      email_dedupe_key: "k",
      access_kept: true,
    },
  });
  const response = await deliver(
    db,
    event({ type: "EXPIRATION", expiration_at_ms: Date.now() - 1000 }),
  );
  assertEquals(response.status, 200);
  assertEquals(applyCall(db)?.p_subscription_status, "none");
  assert(!notified(db));
});

Deno.test("unhandled event types change nothing", async () => {
  const db = backend();
  const response = await deliver(
    db,
    event({ type: "NON_RENEWING_PURCHASE" }),
  );
  assertEquals(response.status, 200);
  assertEquals(db.rpcCalls.length, 0);
});

// Plan switches, shaped like the Google Play events of the 21 Nov 2026 test:
// PRODUCT_CHANGE carries the old plan as product_id, the new one as
// new_product_id, price 0 and the change time as its expiry, for an
// immediate upgrade and a deferred downgrade alike.
function planChange(from: string, to: string) {
  const now = Date.now();
  return event({
    type: "PRODUCT_CHANGE",
    product_id: from,
    new_product_id: to,
    event_timestamp_ms: now - 1000,
    expiration_at_ms: now - 1001,
    price: 0,
    price_in_purchased_currency: 0,
  });
}

const noted = () =>
  backend({
    applyResult: {
      applied: false,
      reason: "plan_change_recorded",
      email_dedupe_key: "k",
    },
  });

Deno.test("monthly → 3 months: the change is noted under the new plan, nothing sent", async () => {
  const db = noted();
  const response = await deliver(
    db,
    planChange("silarah_monthly:monthly", "silarah_three_month:three-month"),
  );
  assertEquals(response.status, 200);
  const call = applyCall(db);
  assertEquals(call?.p_event_type, "PRODUCT_CHANGE");
  assertEquals(call?.p_product_id, "silarah_three_month:three-month");
  assertEquals(call?.p_replaced_product_id, "silarah_monthly:monthly");
  assertEquals(call?.p_price, 0);
  // The new plan's own event sends the messages, not the note.
  assert(!notified(db));
  assertEquals(db.brevoCalls, 0);
  assert(!db.rpcCalls.some((c) => c.fn === "claim_transactional_email"));
});

Deno.test("monthly → 3 months: the new plan's purchase applies with its own expiry", async () => {
  const db = backend();
  const expiry = Date.now() + 92 * DAY;
  const response = await deliver(
    db,
    event({
      product_id: "silarah_three_month:three-month",
      expiration_at_ms: expiry,
      price_in_purchased_currency: 749,
    }),
  );
  assertEquals(response.status, 200);
  const call = applyCall(db);
  assertEquals(call?.p_event_type, "INITIAL_PURCHASE");
  assertEquals(call?.p_product_id, "silarah_three_month:three-month");
  assertEquals(call?.p_subscription_status, "active");
  assertEquals(call?.p_subscription_expires_at, new Date(expiry).toISOString());
  assertEquals(call?.p_price, 749);
  assertEquals(call?.p_replaced_product_id, null);
  assert(notified(db));
});

Deno.test("3 months → monthly: booking is noted, the paid period is not touched", async () => {
  const db = noted();
  const response = await deliver(
    db,
    planChange("silarah_three_month:three-month", "silarah_monthly:monthly"),
  );
  assertEquals(response.status, 200);
  const call = applyCall(db);
  assertEquals(call?.p_event_type, "PRODUCT_CHANGE");
  assertEquals(call?.p_product_id, "silarah_monthly:monthly");
  assertEquals(call?.p_replaced_product_id, "silarah_three_month:three-month");
  assertEquals(db.rpcCalls.length, 1);
  assert(!notified(db));
  assertEquals(db.brevoCalls, 0);
});

Deno.test("3 months → monthly: monthly starts with a renewal at the period end", async () => {
  // Seen live: the booked switch arrives as a RENEWAL under the new plan.
  const db = backend();
  const expiry = Date.now() + 30 * DAY;
  const response = await deliver(
    db,
    event({
      type: "RENEWAL",
      product_id: "silarah_monthly:monthly",
      expiration_at_ms: expiry,
    }),
  );
  assertEquals(response.status, 200);
  const call = applyCall(db);
  assertEquals(call?.p_product_id, "silarah_monthly:monthly");
  assertEquals(call?.p_subscription_expires_at, new Date(expiry).toISOString());
  assert(notified(db));
});

Deno.test("a plan change to an unknown product grants nothing", async () => {
  const db = noted();
  const response = await deliver(
    db,
    planChange("silarah_monthly:monthly", "someone_elses_product:base"),
  );
  assertEquals(response.status, 400);
  assertEquals(db.rpcCalls.length, 0);
});

// ---------------------------------------------------------------------------
// Call-minute packs (docs/voice_calling_spec.md 6)
// ---------------------------------------------------------------------------

function packEvent(overrides: Record<string, unknown> = {}) {
  return event({
    type: "NON_RENEWING_PURCHASE",
    product_id: "silarah_calls_20",
    entitlement_ids: null,
    expiration_at_ms: null,
    period_type: "NORMAL",
    transaction_id: "GPA.3300-0000-0000-00001",
    price: 0.23,
    price_in_purchased_currency: 19,
    ...overrides,
  });
}

const callRpc = (db: Backend, fn: string) =>
  db.rpcCalls.find((call) => call.fn === fn)?.body;

Deno.test("pack purchase credits minutes on the server, never Premium", async () => {
  const db = backend();
  const response = await deliver(db, packEvent());
  assertEquals(response.status, 200);
  const credit = callRpc(db, "call_service_credit_pack");
  assertEquals(credit?.p_user, MEMBER);
  assertEquals(credit?.p_product_id, "silarah_calls_20");
  assertEquals(credit?.p_transaction_id, "GPA.3300-0000-0000-00001");
  assertEquals(applyCall(db), undefined, "no subscription state is written");
});

Deno.test("pack with a purchase-option suffix maps to the product", async () => {
  const db = backend();
  await deliver(db, packEvent({ product_id: "silarah_calls_350:buy" }));
  assertEquals(
    callRpc(db, "call_service_credit_pack")?.p_product_id,
    "silarah_calls_350",
  );
});

Deno.test("pack refund removes minutes", async () => {
  const db = backend({ callResult: { applied: true, minutes: -20 } });
  const response = await deliver(
    db,
    packEvent({
      type: "CANCELLATION",
      cancel_reason: "CUSTOMER_SUPPORT",
      price: -0.23,
    }),
  );
  assertEquals(response.status, 200);
  assert(callRpc(db, "call_service_refund_pack"));
  assertEquals(callRpc(db, "call_service_credit_pack"), undefined);
});

Deno.test("duplicate pack delivery is acknowledged without a second notice", async () => {
  const db = backend({ callResult: { applied: false, reason: "duplicate" } });
  const response = await deliver(db, packEvent());
  assertEquals(response.status, 200);
  assertEquals(notified(db), false);
});

Deno.test("pack database failure asks RevenueCat to retry", async () => {
  const db = backend({ callResult: { __error: true } });
  const response = await deliver(db, packEvent());
  assertEquals(response.status, 500);
  assertEquals(notified(db), false);
});

Deno.test("pack from another app, store or sandbox stranger is rejected", async () => {
  for (
    const overrides of [
      { app_id: "someone_else" },
      { store: "APP_STORE" },
      { environment: "SANDBOX" },
    ]
  ) {
    const db = backend();
    const response = await deliver(db, packEvent(overrides));
    assertEquals(response.status, 400, JSON.stringify(overrides));
    assertEquals(callRpc(db, "call_service_credit_pack"), undefined);
  }
});

Deno.test("a finance retry reuses the same atomic subscription and minute adjustment", async () => {
  const purchaseTime = Date.now() - DAY;
  const refund = event({
    type: "CANCELLATION",
    cancel_reason: "CUSTOMER_SUPPORT",
    expiration_at_ms: Date.now() - 1000,
    price_in_purchased_currency: -299,
    transaction_id: "fixture-payment",
    purchased_at_ms: purchaseTime,
  });
  const db = backend({ financeError: true });
  assertEquals((await deliver(db, refund)).status, 500);
  const first = applyCall(db)!;
  assertEquals(first.p_transaction_id, "fixture-payment");
  assertEquals(first.p_purchased_at_ms, purchaseTime);
  assertEquals(first.p_event_type, "REFUND");
  db.financeError = false;
  db.applyResult = { applied: false, reason: "duplicate_event" };
  db.rpcCalls.length = 0;
  assertEquals((await deliver(db, refund)).status, 200);
  assertEquals(applyCall(db), first);
  assertEquals(booked(db).length, 1);
  assert(!notified(db));
});

Deno.test("a wallet failure retries the entire subscription transaction", async () => {
  const db = backend({ applyError: true });
  const response = await deliver(
    db,
    event({
      type: "CANCELLATION",
      cancel_reason: "CUSTOMER_SUPPORT",
      expiration_at_ms: Date.now() - 1000,
    }),
  );
  assertEquals(response.status, 500);
  assertEquals(booked(db).length, 0);
});

Deno.test("ordinary renewal does not touch call minutes", async () => {
  const db = backend();
  await deliver(db, event({ type: "RENEWAL" }));
  assertEquals(callRpc(db, "call_service_forfeit_included"), undefined);
});

// ---------------------------------------------------------------------------
// Call-pack money integrity (docs/voice_calling_spec.md 6.2, 6.3)
// ---------------------------------------------------------------------------

Deno.test("a pack paid by an anonymous store account is kept for staff, never dropped", async () => {
  const db = backend({ callResult: { stored: true, claimed: false } });
  const response = await deliver(
    db,
    packEvent({
      app_user_id: "$RCAnonymousID:fixture",
      original_app_user_id: "$RCAnonymousID:fixture",
      aliases: ["$RCAnonymousID:fixture"],
    }),
  );
  assertEquals(response.status, 200);
  assertEquals(callRpc(db, "call_service_credit_pack"), undefined);
  const kept = callRpc(db, "call_service_store_unclaimed_pack");
  assertEquals(kept?.p_app_user_id, "$RCAnonymousID:fixture");
  assertEquals(kept?.p_product_id, "silarah_calls_20");
  assertEquals(kept?.p_transaction_id, "GPA.3300-0000-0000-00001");
  assertEquals(kept?.p_reason, "not_a_member");
});

Deno.test("a pack for an account that no longer exists is kept too", async () => {
  const db = backend({
    callResult: { applied: false, reason: "unknown_user" },
  });
  const response = await deliver(db, packEvent());
  assertEquals(response.status, 200);
  assert(callRpc(db, "call_service_credit_pack"));
  assertEquals(
    callRpc(db, "call_service_store_unclaimed_pack")?.p_reason,
    "unknown_user",
  );
});

Deno.test("keeping an unclaimed pack that fails asks RevenueCat to retry", async () => {
  const db = backend({ callResult: { __error: true } });
  const response = await deliver(
    db,
    packEvent({
      app_user_id: "$RCAnonymousID:fixture",
      original_app_user_id: "$RCAnonymousID:fixture",
    }),
  );
  assertEquals(response.status, 500);
});

Deno.test("a pack refund is matched by transaction and tells the member who had it", async () => {
  const OTHER = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d";
  const db = backend({
    callResult: { applied: true, minutes: -20, user_id: OTHER },
  });
  await deliver(
    db,
    packEvent({
      type: "CANCELLATION",
      cancel_reason: "CUSTOMER_SUPPORT",
      price: -0.23,
    }),
  );
  const refund = callRpc(db, "call_service_refund_pack");
  assertEquals(refund?.p_app_user_id, MEMBER);
  assertEquals(refund?.p_transaction_id, "GPA.3300-0000-0000-00001");
  assertEquals(
    db.rpcCalls.find((call) => call.fn === "queue_notification")?.body
      .p_user_id,
    OTHER,
  );
});

Deno.test("a refund waiting for its purchase sends no notice", async () => {
  const db = backend({
    callResult: { applied: false, reason: "pending_purchase" },
  });
  const response = await deliver(
    db,
    packEvent({ type: "CANCELLATION", cancel_reason: "CUSTOMER_SUPPORT" }),
  );
  assertEquals(response.status, 200);
  assertEquals(notified(db), false);
});

Deno.test("a reversed pack refund gives the minutes back", async () => {
  for (const type of ["REFUND_REVERSED", "UNCANCELLATION"]) {
    const db = backend({
      callResult: { applied: true, minutes: 20, user_id: MEMBER },
    });
    const response = await deliver(db, packEvent({ type }));
    assertEquals(response.status, 200, type);
    assertEquals(
      callRpc(db, "call_service_reverse_pack_refund")?.p_transaction_id,
      "GPA.3300-0000-0000-00001",
    );
    assertEquals(callRpc(db, "call_service_credit_pack"), undefined, type);
    assert(notified(db), type);
  }
});

Deno.test("a transfer to a member credits packs paid under the old IDs", async () => {
  const db = backend({ callResult: { claimed: 1 } });
  const response = await deliver(db, {
    event: {
      type: "TRANSFER",
      id: "fixture-transfer-1",
      transferred_from: ["$RCAnonymousID:fixture"],
      transferred_to: [MEMBER],
    },
  });
  assertEquals(response.status, 200);
  const claim = callRpc(db, "call_service_claim_unclaimed_packs");
  assertEquals(claim?.p_user, MEMBER);
  assertEquals(claim?.p_app_ids, ["$RCAnonymousID:fixture"]);
  assert(notified(db));
});

Deno.test("a member's event with an anonymous alias claims packs paid under it", async () => {
  const db = backend({ callResult: { claimed: 0 } });
  await deliver(db, event({ aliases: [MEMBER, "$RCAnonymousID:fixture"] }));
  const claim = callRpc(db, "call_service_claim_unclaimed_packs");
  assertEquals(claim?.p_user, MEMBER);
  assertEquals(claim?.p_app_ids, ["$RCAnonymousID:fixture"]);
  assertEquals(claim?.p_source, "alias");
});

// Money ledger (migration 348): every charge and refund is booked once,
// with the amount the member paid; other events book nothing.
const booked = (db: Backend) =>
  db.rpcCalls.filter((call) => call.fn === "finance_record_store_event")
    .map((call) => call.body.p_event as Record<string, unknown>);

Deno.test("a Premium purchase is booked with the price the member paid", async () => {
  const db = backend({ claimRows: [{ id: "outbox-1" }] });
  await deliver(
    db,
    event({
      tax_percentage: 0.1525,
      commission_percentage: 0.15,
      country_code: "IN",
    }),
  );
  const [row] = booked(db);
  assertEquals(row.type, "INITIAL_PURCHASE");
  assertEquals(row.price_in_purchased_currency, 299);
  assertEquals(row.currency, "INR");
  assertEquals(row.commission_percentage, 0.15);
  assertEquals(row.country_code, "IN");
  assertEquals(booked(db).length, 1);
});

Deno.test("a refund is booked as a negative amount", async () => {
  const db = backend();
  await deliver(
    db,
    event({
      type: "CANCELLATION",
      cancel_reason: "CUSTOMER_SUPPORT",
      price: -3.15,
      price_in_purchased_currency: -299,
    }),
  );
  assertEquals(booked(db).map((row) => row.price_in_purchased_currency), [
    -299,
  ]);
});

Deno.test("events without a charge book nothing", async () => {
  for (
    const overrides of [
      { type: "CANCELLATION", cancel_reason: "UNSUBSCRIBE" },
      { type: "EXPIRATION", expiration_at_ms: Date.now() - 1000 },
      { type: "INITIAL_PURCHASE", price: 0, price_in_purchased_currency: 0 },
    ]
  ) {
    const db = backend();
    await deliver(db, event(overrides));
    assertEquals(booked(db).length, 0, String(overrides.type));
  }
});

Deno.test("a call pack is booked before its minutes are credited", async () => {
  const db = backend();
  await deliver(
    db,
    packEvent({
      price: 1.12,
      price_in_purchased_currency: 99,
      product_id: "silarah_calls_150",
    }),
  );
  const names = db.rpcCalls.map((call) => call.fn);
  const bookedAt = names.indexOf("finance_record_store_event");
  assert(bookedAt >= 0 && bookedAt < names.indexOf("call_service_credit_pack"));
  assertEquals(booked(db)[0].price_in_purchased_currency, 99);
});

Deno.test("a booking failure asks RevenueCat to retry", async () => {
  const db = backend({ financeError: true });
  const response = await deliver(db, packEvent());
  assertEquals(response.status, 500);
  assertEquals(callRpc(db, "call_service_credit_pack"), undefined);
});

const prepaid = (changes: Record<string, unknown> = {}) => {
  const start = Date.now() - 2000;
  return event({
    product_id: "silarah_day_pass:day-pass",
    purchased_at_ms: start,
    expiration_at_ms: start + DAY,
    period_type: "PREPAID",
    transaction_id: "GPA.0000-0000-0000-00001",
    price_in_purchased_currency: 19,
    ...changes,
  });
};

Deno.test("prepaid receipt books once per delivery without recurring-plan side effects", async () => {
  const db = backend();
  assertEquals((await deliver(db, prepaid())).status, 200);
  assertEquals(
    db.rpcCalls.find((c) => c.fn === "apply_verified_day_pass")?.body.p_kind,
    "INITIAL_PURCHASE",
  );
  assertEquals(
    db.rpcCalls.filter((c) => c.fn === "finance_record_store_event").length,
    1,
  );
  assertEquals(applyCall(db), undefined);
  assertEquals(notified(db), false);
  assertEquals(db.brevoCalls, 0);
});
Deno.test("wrong phone reports first: use verified owner for both receipt and ledger", async () => {
  const db = backend();
  const wrong = "00000000-0000-4000-8000-000000000002";
  assertEquals(
    (await deliver(db, prepaid({ app_user_id: wrong, aliases: ["unrelated"] })))
      .status,
    200,
  );
  assertEquals(db.rpcCalls.map((c) => c.fn), [
    "apply_verified_day_pass",
    "apply_verified_day_pass",
    "finance_record_store_event",
  ]);
  assertEquals(db.rpcCalls[0].body.p_buyer_hash, null);
  assertEquals(db.rpcCalls[1].body.p_buyer_hash, "A".repeat(43) + "=");
  assert(!JSON.stringify(db.rpcCalls).includes(wrong));
  assertEquals(
    (db.rpcCalls[2].body.p_event as Record<string, string>).app_user_id,
    MEMBER,
  );
});
Deno.test("transient Play failure cannot fall back to the reporting identity", async () => {
  const db = backend();
  assertEquals(
    (await deliver(db, prepaid({ transaction_id: "GPA.0000-0000-0000-99999" })))
      .status,
    503,
  );
  assertEquals(db.rpcCalls.length, 1);
  assertEquals(db.rpcCalls[0].body.p_buyer_hash, null);
});
Deno.test("reject invalid, extended, wrong-store or switched prepaid products", async () => {
  for (
    const changes of [
      { product_id: "silarah_day_pass:monthly" },
      { store: "TEST_STORE" },
      { expiration_at_ms: Date.now() + DAY },
      { expiration_at_ms: null },
      { purchased_at_ms: null },
      { transaction_id: "" },
      { period_type: "NORMAL" },
      { period_type: null },
      { entitlement_ids: [] },
      { type: "PRODUCT_CHANGE", new_product_id: "silarah_monthly:monthly" },
      {
        type: "PRODUCT_CHANGE",
        product_id: "silarah_monthly:monthly",
        new_product_id: "silarah_day_pass:day-pass",
      },
    ]
  ) {
    const db = backend();
    assertEquals((await deliver(db, prepaid(changes))).status, 400);
    assertEquals(
      db.rpcCalls.some((c) => c.fn === "apply_verified_day_pass"),
      false,
    );
    assertEquals(applyCall(db), undefined);
  }
});
Deno.test("prepaid refund, reversal, expiry and transient failure", async () => {
  for (const kind of ["REFUND", "REFUND_REVERSED", "EXPIRATION"]) {
    const db = backend();
    const receipt = prepaid(
      kind === "REFUND"
        ? {
          type: "CANCELLATION",
          cancel_reason: "CUSTOMER_SUPPORT",
          price_in_purchased_currency: -19,
        }
        : { type: kind },
    );
    assertEquals((await deliver(db, receipt)).status, 200);
    assertEquals(
      db.rpcCalls.find((c) => c.fn === "apply_verified_day_pass")?.body.p_kind,
      kind,
    );
    assertEquals(applyCall(db), undefined);
  }
  assertEquals(
    (await deliver(backend({ applyError: true }), prepaid())).status,
    500,
  );
  assertEquals(
    (await deliver(backend({ financeError: true }), prepaid())).status,
    500,
  );
});
