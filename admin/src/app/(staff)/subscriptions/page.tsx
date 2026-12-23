import { RotateCcw, WalletCards } from "lucide-react";
import { EmptyState, PageHeader, Stat, StatusPill, formatDateTime } from "@/components/ui";
import { requireAdmin } from "@/lib/auth";
import { getSubscribers, getSubscriptionSummary } from "@/lib/operations";

export const metadata = { title: "Subscriptions" };

function money(amount: number, currency: string) {
  if (!/^[A-Z]{3}$/.test(currency)) return `${Number(amount).toLocaleString("en-IN")} ${currency}`;
  return Number(amount).toLocaleString("en-IN", { style: "currency", currency, maximumFractionDigits: 0 });
}

function planName(productId: string | null) {
  if (!productId) return "Unknown plan";
  const id = productId.toLowerCase();
  if (id === "silarah_day_pass:day-pass" || id === "silarah_day_pass") return "Premium · 24 hours";
  if (id.includes("three_month") || id.includes("3_month") || id.includes("quarter")) return "Premium · 3 months";
  if (id.includes("annual") || id.includes("year")) return "Premium · 12 months";
  if (id.includes("month")) return "Premium · monthly";
  return productId;
}

export default async function SubscriptionsPage() {
  await requireAdmin();
  const [summary, subscribers] = await Promise.all([getSubscriptionSummary(), getSubscribers()]);
  const total = summary.active + summary.grace + (summary.dayPasses ?? 0);

  return (
    <div className="stack-lg">
      <PageHeader
        eyebrow="Members"
        title="Subscriptions"
        lede="A 24-hour pass ends at the time shown and never renews. Gross Premium sales exclude minute packs, test payments and excluded entries. See Money for fees and refunds."
      />
      <div className="stat-grid">
        <Stat label="Recurring plans" value={summary.active} icon={WalletCards} />
        {summary.dayPasses != null && <Stat label="24-hour passes" value={summary.dayPasses} hint="Prepaid · no renewal" icon={WalletCards} />}
        <Stat label="In billing grace" value={summary.grace} hint="Payment retrying" tone={summary.grace > 0 ? "alert" : undefined} />
        <Stat label="Refund events" value={summary.refunds} icon={RotateCcw} />
        {summary.revenue.length === 0 ? (
          <Stat label="Gross revenue" value="—" hint="No purchases recorded yet" />
        ) : summary.revenue.map((row) => (
          <Stat key={row.currency} label={`Gross revenue · ${row.currency}`} value={money(row.gross, row.currency)} />
        ))}
      </div>

      <section className="card">
        <div className="card-head">
          <h2><WalletCards size={16} /> Current paid members</h2>
          <span className="muted">{subscribers.length < total ? `First ${subscribers.length} of ${total.toLocaleString("en-IN")}, earliest end date first` : "Earliest end date first"}</span>
        </div>
        {subscribers.length === 0 ? (
          <EmptyState icon={WalletCards} title="No active paid plans">Paid plans appear here with their expiry or renewal time.</EmptyState>
        ) : (
          <div className="table-wrap">
            <table className="table">
              <thead><tr><th>Member</th><th>Plan</th><th>Status</th><th>Renews or ends</th><th className="right">Gross paid (INR)</th></tr></thead>
              <tbody>
                {subscribers.map((item) => (
                  <tr key={item.user_id}>
                    <td><span className="cell-main">{item.name || "Unnamed"}</span><span className="cell-sub">{item.country_code || "—"}</span></td>
                    <td>{planName(item.product_id)}</td>
                    <td><StatusPill status={item.subscription_status} /></td>
                    <td className="num">{item.subscription_status === "day_pass" ? "Ends " : ""}{formatDateTime(item.subscription_expires_at)}</td>
                    <td className="right num">{money(item.total_paid ?? 0, "INR")}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </div>
  );
}
