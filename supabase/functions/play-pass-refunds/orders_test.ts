import { assert, assertEquals } from "@std/assert";
import { evidence, readPlayOrder } from "./orders.ts";
import { handler } from "./index.ts";

const sale = {
  order_id: "GPA.0000-0000-0000-00001..2",
  lease: "a",
  sale_id: "b",
  currency: "INR",
  paise: 1900,
};
const total = { currencyCode: "INR", units: "19" };
const line = {
  productId: "silarah_day_pass",
  subscriptionDetails: { basePlanId: "day-pass" },
};
const processed = {
  orderId: sale.order_id,
  state: "PROCESSED",
  lineItems: [line],
  total,
};
const time = "2026-12-21T05:30:00.000Z";
const full = {
  ...processed,
  state: "REFUNDED",
  orderHistory: { refundEvent: { eventTime: time, refundDetails: { total } } },
};
const partial = {
  ...processed,
  state: "PARTIALLY_REFUNDED",
  orderHistory: {
    partialRefundEvents: [
      {
        processTime: time,
        state: "PROCESSED_SUCCESSFULLY",
        refundDetails: { total: { ...total, units: "7", nanos: 500000000 } },
      },
    ],
  },
};

Deno.test("Play confirms a refund independently of an early or natural entitlement expiry", () => {
  assertEquals(evidence(sale, full), {
    order: sale.order_id,
    state: "refunded",
    refunds: [{ at: time, paise: 1900 }],
  });
  assertEquals(evidence(sale, processed), {
    order: sale.order_id,
    state: "processed",
  });
  for (
    const state of [
      "PENDING",
      "CANCELED",
      "STATE_UNSPECIFIED",
      "REFUNDED",
      "PARTIALLY_REFUNDED",
    ]
  ) {
    assertEquals(evidence(sale, { ...processed, state }).state, "mismatch");
  }
  assertEquals(
    evidence(sale, { ...processed, state: "PENDING_REFUND" }).state,
    "pending",
  );
});

Deno.test("reject unrelated orders, truncated renewal IDs, minute packs, multiple lines and inconsistent amounts", () => {
  for (
    const other of [
      { ...full, orderId: sale.order_id.split("..")[0] },
      { ...full, lineItems: [{ ...line, productId: "silarah_calls_20" }] },
      {
        ...full,
        lineItems: [{ ...line, subscriptionDetails: { basePlanId: "other" } }],
      },
      { ...full, lineItems: [line, line] },
      { ...full, total: { ...total, currencyCode: "USD" } },
      { ...full, total: { ...total, units: "299" } },
      { ...full, total: { ...total, nanos: 1 } },
      {
        ...full,
        orderHistory: {
          refundEvent: { eventTime: "invalid", refundDetails: { total } },
        },
      },
      {
        ...full,
        orderHistory: {
          refundEvent: {
            eventTime: time,
            refundDetails: { total: { ...total, units: "18" } },
          },
        },
      },
      { ...full, state: "PROCESSED" },
    ]
  ) assertEquals(evidence(sale, other).state, "mismatch");
});
Deno.test("partial refunds preserve paise and event times and never include an unprocessed refund", () => {
  assertEquals(evidence(sale, partial), {
    order: sale.order_id,
    state: "partial",
    refunds: [{ at: time, paise: 750 }],
  });
  const complete = {
    ...full,
    orderHistory: {
      ...partial.orderHistory,
      refundEvent: {
        eventTime: time,
        refundDetails: { total: { ...total, units: "11", nanos: 500000000 } },
      },
    },
  };
  assertEquals(evidence(sale, complete).state, "refunded");
  assertEquals(
    evidence(sale, {
      ...full,
      orderHistory: { ...partial.orderHistory, ...full.orderHistory },
    }).state,
    "mismatch",
  );
  assertEquals(
    evidence(sale, {
      ...partial,
      orderHistory: { partialRefundEvents: [{ state: "PENDING" }] },
    }).state,
    "pending",
  );
});
Deno.test("Play request uses GET, fixed package and exact order, without retaining private fields", async () => {
  const result = await readPlayOrder(
    sale,
    "fixture",
    ((url, opts) => {
      assertEquals(
        String(url),
        "https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.silarah.app/orders/" +
          sale.order_id,
      );
      const init = opts as RequestInit;
      assertEquals(init?.method ?? "GET", "GET");
      assertEquals(init?.redirect, "error");
      return Promise.resolve(
        Response.json({ ...full, purchaseToken: "private", buyerAddress: {} }),
      );
    }) as typeof fetch,
  );
  assertEquals(result, evidence(sale, full));
  assert(!JSON.stringify(result).includes("private"));
});
Deno.test("permission errors, network outages and wrong IDs cannot create a refund", async () => {
  for (const status of [401, 403, 404, 429, 503]) {
    const value = await readPlayOrder(
      sale,
      "fixture",
      (() => Promise.resolve(new Response(null, { status }))) as typeof fetch,
    );
    assertEquals(
      value.state,
      status === 404 ? "mismatch" : status < 404 ? "denied" : "unavailable",
    );
  }
  const throws = (() => {
    throw Error("offline");
  }) as typeof fetch;
  assertEquals(
    (await readPlayOrder(sale, "fixture", throws)).state,
    "unavailable",
  );
  assertEquals(
    (await readPlayOrder({ ...sale, order_id: "../refund" }, "fixture", throws))
      .state,
    "mismatch",
  );
});
Deno.test("unauthenticated callers cannot trigger the worker or supply a fake order", async () => {
  for (const method of ["GET", "POST"]) {
    assertEquals(
      (await handler(new Request("http://localhost", { method }))).status,
      403,
    );
  }
});
