// Narrow, read-only Play integration. Never persist or log the raw Order:
// it can include a purchase token, address and other customer information.
export type Sale = {
  sale_id: string;
  lease: string;
  order_id: string;
  currency: string;
  paise: number;
};
type Money = { currencyCode?: string; units?: string; nanos?: number };
type Refund = {
  eventTime?: string;
  processTime?: string;
  state?: string;
  refundDetails?: { total?: Money };
};
type Order = {
  orderId?: string;
  state?: string;
  total?: Money;
  lineItems?: {
    productId?: string;
    subscriptionDetails?: { basePlanId?: string };
  }[];
  orderHistory?: { refundEvent?: Refund; partialRefundEvents?: Refund[] };
};

function paise(m?: Money) {
  if (m?.currencyCode !== "INR" || !/^\d+$/.test(m.units ?? "0")) return NaN;
  const nanos = m.nanos ?? 0;
  if (
    !Number.isInteger(nanos) || nanos < 0 || nanos >= 1e9 || nanos % 1e7 !== 0
  ) return NaN;
  const amount = Number(m.units ?? 0) * 100 + nanos / 1e7;
  return Number.isSafeInteger(amount) ? amount : NaN;
}

const mismatch = { state: "mismatch" } as const;
const gpa = /^GPA\.\d{4}-\d{4}-\d{4}-\d{5}(?:\.\.\d+)?$/;

export function evidence(sale: Sale, order: Order) {
  if (
    !gpa.test(sale.order_id) || order?.orderId !== sale.order_id ||
    !Array.isArray(order.lineItems) || order.lineItems.length !== 1 ||
    order.lineItems[0]?.productId !== "silarah_day_pass" ||
    order.lineItems[0].subscriptionDetails?.basePlanId !== "day-pass" ||
    sale.currency !== "INR" || !Number.isSafeInteger(sale.paise) ||
    sale.paise <= 0 ||
    paise(order.total) !== sale.paise
  ) return mismatch;
  const history = order.orderHistory;
  const parts = history?.partialRefundEvents ?? [];
  if (!Array.isArray(parts)) return mismatch;
  const proof = { order: sale.order_id };
  if (
    order.state === "PENDING_REFUND" ||
    parts.some((p) => p?.state === "PENDING")
  ) {
    return { ...proof, state: "pending" };
  }
  if (order.state === "PROCESSED" && !parts.length && !history?.refundEvent) {
    return { ...proof, state: "processed" };
  }
  const full = order.state === "REFUNDED";
  if (
    (!full && order.state !== "PARTIALLY_REFUNDED") ||
    full !== !!history?.refundEvent ||
    parts.some((p) => p?.state !== "PROCESSED_SUCCESSFULLY")
  ) return mismatch;
  const refunds = parts.map((p) => ({
    paise: paise(p.refundDetails?.total),
    at: p.processTime,
  }));
  const final = history?.refundEvent;
  if (final) {
    refunds.push({
      paise: paise(final.refundDetails?.total),
      at: final.eventTime,
    });
  }
  if (
    !refunds.length ||
    refunds.some((r) =>
      !(r.paise > 0) || !r.at || !Number.isFinite(Date.parse(r.at))
    )
  ) return mismatch;
  const total = refunds.reduce((sum, r) => sum + r.paise, 0);
  if (full ? total !== sale.paise : total >= sale.paise) return mismatch;
  refunds.sort((a, b) => Date.parse(a.at!) - Date.parse(b.at!));
  return { ...proof, state: full ? "refunded" : "partial", refunds };
}

export async function readPlayOrder(
  sale: Sale,
  token: string,
  request: typeof fetch = fetch,
) {
  if (!gpa.test(sale.order_id)) return mismatch;
  const path =
    "https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.silarah.app/orders/";
  try {
    const res = await request(path + encodeURIComponent(sale.order_id), {
      redirect: "error",
      headers: { Authorization: "Bearer " + token },
      signal: AbortSignal.timeout(7000),
    });
    if (!res.ok) {
      await res.body?.cancel();
      return {
        state: [401, 403].includes(res.status)
          ? "denied"
          : res.status === 404
          ? "mismatch"
          : "unavailable",
      };
    }
    return evidence(sale, await res.json());
  } catch {
    return { state: "unavailable" };
  }
}
