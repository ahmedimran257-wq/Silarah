import Link from "next/link";
import { Landmark } from "lucide-react";
import { SubmitButton } from "@/components/client-ui";
import { EmptyState } from "@/components/ui";
import { deleteFinancePayout, saveFinancePayout } from "@/app/(staff)/actions";
import {
  getFinancePayouts, inr, monthLabel, todayIst,
  type DateRange, type FinanceOverview, type FinancePayout,
} from "@/lib/finance";
import type { MoneyParams } from "./page";

export async function PayoutsTab({
  range, overview, params, returnTo, rangeQuery,
}: {
  range: DateRange;
  overview: FinanceOverview | null;
  params: MoneyParams;
  returnTo: string;
  rangeQuery: string;
}) {
  let payouts: FinancePayout[] | null = null;
  try {
    payouts = await getFinancePayouts(range.from, range.to);
  } catch {
    payouts = null;
  }
  const editing = params.edit ? payouts?.find((row) => row.id === params.edit) ?? null : null;
  const today = todayIst();
  const [year, month] = today.split("-").map(Number);
  const lastMonth = month === 1 ? `${year - 1}-12` : `${year}-${String(month - 1).padStart(2, "0")}`;
  const rows = (overview?.reconciliation ?? []).filter((row) => row.expected !== 0 || row.received !== 0);

  return (
    <div className="stack-lg">
      <div className="notice info">
        <span>
          Google pays each month&apos;s earnings around the 15th of the next month. When the money reaches your bank,
          record it here with the month it is for. The check below compares it with what Google should pay for that month;
          a small difference is normal (exchange rounding, tax, refunds after month end). Play Console → Download reports →
          Financial has the exact earnings report.
        </span>
      </div>

      <div className="split">
        <section className="card" id="payout-form">
          <div className="card-head">
            <h2>{editing ? "Change payout" : "Record a payout"}</h2>
            {editing ? <Link className="link" href={`/money?tab=payouts&${rangeQuery}`} prefetch={false}>Cancel</Link> : null}
          </div>
          <form action={saveFinancePayout} className="card-body stack">
            <input type="hidden" name="id" value={editing?.id ?? ""} />
            <input type="hidden" name="returnTo" value={returnTo} />
            <div className="form-grid">
              <label className="field">Date it reached the bank
                <input type="date" name="receivedOn" className="input" required defaultValue={editing?.received_on ?? today} />
              </label>
              <label className="field">For sales in
                <input type="month" name="periodMonth" className="input" required defaultValue={editing ? editing.period_month.slice(0, 7) : lastMonth} />
              </label>
              <label className="field">Amount received (₹)
                <input type="number" name="amount" className="input" required step="0.01" defaultValue={editing?.amount_inr ?? ""} placeholder="as on the bank statement" />
              </label>
              <label className="field">From
                <select name="source" className="select" defaultValue={editing?.source ?? "google_play"}>
                  <option value="google_play">Google Play</option>
                  <option value="other">Other</option>
                </select>
              </label>
              <label className="field">Bank or payout reference
                <input name="reference" className="input" maxLength={120} defaultValue={editing?.reference ?? ""} />
              </label>
              <label className="field">Note
                <input name="note" className="input" maxLength={500} defaultValue={editing?.note ?? ""} />
              </label>
            </div>
            <div className="form-actions">
              <SubmitButton className="btn btn-primary">{editing ? "Save changes" : "Record payout"}</SubmitButton>
            </div>
          </form>
        </section>

        <section className="card">
          <div className="card-head"><h2>Payout check</h2></div>
          {rows.length === 0 ? (
            <EmptyState icon={Landmark} title="Nothing to check yet">Months with sales or payouts appear here.</EmptyState>
          ) : (
            <div className="table-wrap">
              <table className="table">
                <thead><tr><th>Month</th><th className="right">Google should pay</th><th className="right">Received</th><th className="right">Difference</th></tr></thead>
                <tbody>
                  {rows.map((row) => {
                    const off = Math.abs(row.difference) > Math.max(50, Math.abs(row.expected) * 0.03);
                    return (
                      <tr key={row.month}>
                        <td>{monthLabel(row.month, true)}</td>
                        <td className="right num">{inr(row.expected, true)}</td>
                        <td className="right num">{row.payout_count ? inr(row.received, true) : <span className="muted">not recorded</span>}</td>
                        <td className={`right num ${off && row.payout_count ? "money-neg" : ""}`}>
                          {row.payout_count ? inr(row.difference, true) : "—"}
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
        </section>
      </div>

      <section className="card">
        <div className="card-head"><h2>Payouts in {range.label}</h2></div>
        {!payouts ? (
          <EmptyState icon={Landmark} title="Payouts could not be loaded">Refresh the page.</EmptyState>
        ) : payouts.length === 0 ? (
          <EmptyState icon={Landmark} title="No payouts recorded">Record each Google payout when it reaches your bank.</EmptyState>
        ) : (
          <div className="table-wrap">
            <table className="table">
              <thead><tr><th>Received</th><th>For</th><th>From</th><th className="right">Amount</th><th>Reference</th><th className="right">Actions</th></tr></thead>
              <tbody>
                {payouts.map((row) => (
                  <tr key={row.id}>
                    <td className="num">{row.received_on}</td>
                    <td>{monthLabel(row.period_month, true)}</td>
                    <td>{row.source === "google_play" ? "Google Play" : "Other"}</td>
                    <td className="right num"><strong>{inr(row.amount_inr, true)}</strong></td>
                    <td><span className="cell-main">{row.reference ?? "—"}</span>{row.note ? <span className="cell-sub">{row.note}</span> : null}</td>
                    <td className="right">
                      <div className="row" style={{ justifyContent: "flex-end" }}>
                        <Link className="btn btn-sm btn-ghost" href={`/money?tab=payouts&${rangeQuery}&edit=${row.id}#payout-form`} prefetch={false}>Change</Link>
                        <details className="disclosure">
                          <summary className="btn btn-sm btn-ghost">Remove</summary>
                          <form action={deleteFinancePayout} className="popover-form">
                            <input type="hidden" name="id" value={row.id} />
                            <input type="hidden" name="returnTo" value={returnTo} />
                            <label className="field">Reason
                              <input name="reason" className="input" required minLength={5} maxLength={500} placeholder="e.g. Entered twice" />
                            </label>
                            <SubmitButton className="btn btn-sm btn-danger">Remove payout</SubmitButton>
                          </form>
                        </details>
                      </div>
                    </td>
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
