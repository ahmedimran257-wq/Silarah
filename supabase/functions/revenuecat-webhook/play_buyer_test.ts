import { assertEquals, assertRejects } from "@std/assert";
import { readPlayBuyer } from "./play_buyer.ts";

Deno.test("Play attestation binds exact order, app, account, prepaid product, time and sandbox", async () => {
  const real = globalThis.fetch;
  const purchaseMs = Date.now() - 500;
  const expiryMs = purchaseMs + 300000;
  const order = "GPA.0000-0000-0000-00001..1";
  const buyer = "A".repeat(43) + "=";
  const line = {
    latestSuccessfulOrderId: order,
    productId: "silarah_day_pass",
    offerDetails: { basePlanId: "day-pass" },
    prepaidPlan: {},
    expiryTime: new Date(expiryMs).toISOString(),
  };
  const validOrder = {
    orderId: order,
    state: "PROCESSED",
    purchaseToken: "fixture/only",
    createTime: new Date(purchaseMs).toISOString(),
    total: { currencyCode: "INR", units: "15" },
    lineItems: [{
      productId: line.productId,
      subscriptionDetails: line.offerDetails,
    }],
  };
  const validSub = {
    subscriptionState: "SUBSCRIPTION_STATE_ACTIVE",
    regionCode: "IN",
    testPurchase: {},
    externalAccountIdentifiers: { obfuscatedExternalAccountId: buyer },
    lineItems: [line],
  };
  const claim = {
    order,
    environment: "SANDBOX",
    grant: true,
    purchaseMs,
    expiryMs,
    currency: "INR",
    amount: 15,
  };
  let first: unknown = validOrder, second: unknown = validSub;
  const verify = () => readPlayBuyer(claim, () => Promise.resolve("fixture"));
  try {
    globalThis.fetch = (input, init) => {
      const target = new URL(String(input));
      assertEquals(target.origin, "https://androidpublisher.googleapis.com");
      assertEquals((init as RequestInit)?.redirect, "error");
      const prefix = "/androidpublisher/v3/applications/com.silarah.app/";
      if (target.pathname === prefix + "orders/" + order) {
        return Promise.resolve(Response.json(first));
      }
      assertEquals(
        target.pathname,
        prefix + "purchases/subscriptionsv2/tokens/fixture%2Fonly",
      );
      return Promise.resolve(Response.json(second));
    };
    assertEquals(await verify(), { buyer, orderMs: purchaseMs });
    for (
      const patch of [
        { state: "REFUNDED" },
        { lineItems: [] },
        { orderId: order.slice(0, -3) },
        { total: { currencyCode: "INR", units: "19" } },
        { purchaseToken: "" },
        { createTime: "?" },
      ]
    ) {
      first = { ...validOrder, ...patch };
      await assertRejects(verify);
    }
    first = validOrder;
    for (
      const patch of [
        { externalAccountIdentifiers: {} },
        { testPurchase: undefined },
        { regionCode: "US" },
        { subscriptionState: "SUBSCRIPTION_STATE_EXPIRED" },
        { lineItems: [line, line] },
        ...[
          { latestSuccessfulOrderId: order + "2" },
          { productId: "silarah_monthly" },
          { prepaidPlan: undefined },
          { offerDetails: {} },
          { expiryTime: new Date(expiryMs - 1).toISOString() },
        ].map((p) => ({ lineItems: [{ ...line, ...p }] })),
      ]
    ) {
      second = { ...validSub, ...patch };
      await assertRejects(verify);
    }
    second = validSub;
    claim.environment = "PRODUCTION";
    await assertRejects(verify);
    second = { ...validSub, testPurchase: undefined };
    assertEquals(await verify(), { buyer, orderMs: purchaseMs });
  } finally {
    globalThis.fetch = real;
  }
});
