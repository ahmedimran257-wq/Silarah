import { playToken } from "../_shared/play_reader.ts";

const api =
  "https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.silarah.app/";
export const playOrder = /^GPA\.\d{4}-\d{4}-\d{4}-\d{5}(?:\.\.\d+)?$/;

export type Claim = {
  order: string;
  environment: string;
  purchaseMs: number;
  expiryMs: number | null;
  grant: boolean;
  amount?: number;
  currency?: string;
};

// An order ID comes from the authenticated webhook. Never accept a token
// or an account identifier from the app, or expose either in an error.
export async function readPlayBuyer(
  claim: Claim,
  token = () => playToken(Deno.env.get("PLAY_ORDERS_READER_B64") ?? ""),
) {
  if (
    !playOrder.test(claim.order) ||
    !["SANDBOX", "PRODUCTION"].includes(claim.environment)
  ) throw Error("invalid order");
  const bearer = await token();
  async function read(path: string) {
    const r = await fetch(api + path, {
      headers: { Authorization: "Bearer " + bearer },
      redirect: "error",
      signal: AbortSignal.timeout(7000),
    });
    if (!r.ok) throw Error("Play temporarily unavailable");
    return await r.json();
  }
  const order = await read("orders/" + encodeURIComponent(claim.order));
  const orderMs = Date.parse(order?.createTime);
  const item = order?.lineItems?.[0];
  if (
    order?.orderId !== claim.order || !Array.isArray(order.lineItems) ||
    order.lineItems.length !== 1 || item?.productId !== "silarah_day_pass" ||
    item?.subscriptionDetails?.basePlanId !== "day-pass" ||
    typeof order.purchaseToken !== "string" || !order.purchaseToken ||
    !Number.isFinite(orderMs) || !Number.isSafeInteger(claim.purchaseMs) ||
    order.total?.currencyCode !== "INR" ||
    (claim.grant && (order.state !== "PROCESSED" ||
      claim.currency !== "INR" || !claim.amount || claim.amount <= 0 ||
      Number(order.total.units ?? 0) + (order.total.nanos ?? 0) / 1e9 !==
        claim.amount))
  ) throw Error("invalid pass order");

  const sub = await read(
    "purchases/subscriptionsv2/tokens/" +
      encodeURIComponent(order.purchaseToken),
  );
  const buyer = sub?.externalAccountIdentifiers?.obfuscatedExternalAccountId;
  const line = sub?.lineItems?.[0];
  const expiry = Date.parse(line?.expiryTime);
  if (
    typeof buyer !== "string" || !/^[a-zA-Z0-9+/]{43}=$/.test(buyer) ||
    Boolean(sub.testPurchase) !== (claim.environment === "SANDBOX") ||
    sub.regionCode !== "IN" || !Array.isArray(sub.lineItems) ||
    sub.lineItems.length !== 1 ||
    line?.latestSuccessfulOrderId !== claim.order ||
    line?.productId !== "silarah_day_pass" || !line.prepaidPlan ||
    line.offerDetails?.basePlanId !== "day-pass" ||
    !Number.isFinite(expiry) ||
    (claim.grant && (!claim.expiryMs || claim.expiryMs > expiry ||
      (expiry > Date.now() &&
        sub.subscriptionState !== "SUBSCRIPTION_STATE_ACTIVE") ||
      (expiry <= Date.now() &&
        sub.subscriptionState !== "SUBSCRIPTION_STATE_EXPIRED")))
  ) throw Error("pass could not be verified");
  return { buyer, orderMs };
}
