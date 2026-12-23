import Link from "next/link";
import { Wallet } from "lucide-react";
import { SubmitButton } from "@/components/client-ui";
import { EmptyState, StatusPill, formatDateTime } from "@/components/ui";
import { setFinanceTransactionExcluded } from "@/app/(staff)/actions";
import {
  getFinanceTransactions, inr, money, percent, transactionFilters, transactionKinds,
  type DateRange,
} from "@/lib/finance";
import type { MoneyParams } from "./page";

const pageSize = 100;
const kindTone: Record<string, string> = {
  subscription_new: "active",
  subscription_renewal: "approved",
  pack_sale: "queued",
  refund: "rejected",
  refund_reversed: "pending",
};

export async function TransactionsTab({
  range, includeSandbox, params, rangeQuery, returnTo,
}: {
  range: DateRange;
  includeSandbox: boolean;
  params: MoneyParams;
  rangeQuery: string;
  returnTo: string;
}) {
  const kind = params.kind && params.kind in transactionFilters ? params.kind : "";
  const search = (params.q ?? "").trim().slice(0, 120);
  const page = Math.max(1, Math.min(1000, Number.parseInt(params.page ?? "1", 10) || 1));
  let result: Awaited<ReturnType<typeof getFinanceTransactions>> | null = null;
  try {
    result = await getFinanceTransactions({
      from: range.from,
      to: range.to,
      kind: kind || null,
      query: search || null,
      includeSandbox,
      limit: pageSize,
      offset: (page - 1) * pageSize,
    });
  } catch {
    result = null;
  }
  const filterQuery = `${rangeQuery}${kind ? `&kind=${kind}` : ""}${search ? `&q=${encodeURIComponent(search)}` : ""}`;
  const back = `${returnTo}${kind ? `&kind=${kind}` : ""}${search ? `&q=${encodeURIComponent(search)}` : ""}${page > 1 ? `&page=${page}` : ""}`;
  const pages = result ? Math.max(1, Math.ceil(result.total / pageSize)) : 1;

  return (
    <div className="stack">
      <form className="toolbar" method="get" action="/money">
        <input type="hidden" name="tab" value="transactions" />
        {Object.entries(Object.fromEntries(new URLSearchParams(rangeQuery))).map(([key, value]) => (
          <input key={key} type="hidden" name={key} value={value} />
        ))}
        <div className="row">
          <select name="kind" className="select" defaultValue={kind} aria-label="Show">
            {Object.entries(transactionFilters).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
          </select>
          <input name="q" className="input" defaultValue={search} placeholder="Member ID, order ID (GPA.…) or product" aria-label="Search payments" />
          <button type="submit" className="btn">Filter</button>
        </div>
        {result ? <span className="muted">{result.total.toLocaleString("en-IN")} payments · counted total {inr(result.sum, true)}</span> : null}
      </form>

      <section className="card">
        {!result ? (
          <EmptyState icon={Wallet} title="Payments could not be loaded">Refresh the page.</EmptyState>
        ) : result.rows.length === 0 ? (
          <EmptyState icon={Wallet} title="No payments match">Change the period or the filter.</EmptyState>
        ) : (
          <div className="table-wrap">
            <table className="table">
              <thead>
                <tr>
                  <th>When</th><th>Member</th><th>What</th><th className="right">Paid</th>
                  <th className="right">Google pays</th><th>Details</th><th className="right">Totals</th>
                </tr>
              </thead>
              <tbody>
                {result.rows.map((row) => (
                  <tr key={row.id} className={row.excluded ? "is-muted" : undefined}>
                    <td className="num">{formatDateTime(row.occurred_at)}</td>
                    <td>
                      {row.user_id ? (
                        <Link className="link" href={`/users/${row.user_id}`} prefetch={false}>{row.member_name || "Member"}</Link>
                      ) : <span className="muted">Deleted or unknown</span>}
                    </td>
                    <td>
                      <span className="cell-main">{row.label ?? row.product_id ?? "—"}</span>
                      <span className="row"><StatusPill status={kindTone[row.kind] ?? "plain"} label={transactionKinds[row.kind] ?? row.kind} />
                        {row.environment === "SANDBOX" ? <span className="pill info">test</span> : null}
                        {row.pass_review ? <span className="pill warn">Check refund</span> : null}
                        {row.is_estimated ? <span className="pill warn" title={row.estimate_note ?? undefined}>estimated</span> : null}
                        {row.excluded ? <span className="pill plain" title={row.excluded_reason ?? undefined}>left out</span> : null}
                      </span>
                    </td>
                    <td className={`right num ${row.amount < 0 ? "money-neg" : ""}`}><strong>{money(row.amount, row.currency)}</strong></td>
                    <td className="right num">{row.currency === "INR" ? inr(row.expected_proceeds, true) : money(row.expected_proceeds, row.currency)}</td>
                    <td>
                      <details className="disclosure">
                        <summary className="text-button">Show</summary>
                        <dl className="kv popover-form">
                          <div><dt>Order ID</dt><dd className="wrap-anywhere">{row.transaction_id ?? "—"}</dd></div>
                          {row.pass_review ? <div><dt>Refund check</dt><dd>Match this order ID in Google Play Order management. An early expiry alone does not confirm a refund.</dd></div> : null}
                          <div><dt>Event ID</dt><dd className="wrap-anywhere">{row.provider_event_id}</dd></div>
                          <div><dt>Store</dt><dd>{row.store ?? "—"}</dd></div>
                          <div><dt>Environment</dt><dd>{row.environment ?? "not recorded"}</dd></div>
                          <div><dt>Buyer country</dt><dd>{row.country_code ?? "—"}</dd></div>
                          <div><dt>Store tax</dt><dd>{percent(row.store_tax_rate)}</dd></div>
                          <div><dt>Store fee</dt><dd>{row.store_commission_rate == null ? "default" : percent(row.store_commission_rate)}</dd></div>
                          <div><dt>Plan period</dt><dd>{row.period_type ?? "—"}{row.renewal_number ? ` · renewal ${row.renewal_number}` : ""}</dd></div>
                          <div><dt>Offer code</dt><dd>{row.offer_code ?? "—"}</dd></div>
                          <div><dt>Recorded from</dt><dd>{row.source === "google_play_orders" ? "Google Play · verified refund" : row.source === "history_import" ? "History import" : "Google Play via RevenueCat"}</dd></div>
                          {row.estimate_note ? <div><dt>Note</dt><dd>{row.estimate_note}</dd></div> : null}
                          {row.excluded_reason ? <div><dt>Left out because</dt><dd>{row.excluded_reason}</dd></div> : null}
                        </dl>
                      </details>
                    </td>
                    <td className="right">
                      <details className="disclosure">
                        <summary className="text-button">{row.excluded ? "Count again" : "Leave out"}</summary>
                        <form action={setFinanceTransactionExcluded} className="popover-form">
                          <input type="hidden" name="id" value={row.id} />
                          <input type="hidden" name="excluded" value={row.excluded ? "false" : "true"} />
                          <input type="hidden" name="returnTo" value={back} />
                          <label className="field">Reason (kept in the audit trail)
                            <input name="reason" className="input" required minLength={5} maxLength={500} placeholder={row.excluded ? "e.g. Real payment, wrongly left out" : "e.g. My own test purchase"} />
                          </label>
                          <SubmitButton className="btn btn-sm">{row.excluded ? "Count in totals" : "Leave out of totals"}</SubmitButton>
                        </form>
                      </details>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      {result && pages > 1 ? (
        <nav className="pager" aria-label="Payment pages">
          {page > 1 ? <Link className="btn btn-sm" href={`/money?tab=transactions&${filterQuery}&page=${page - 1}`} prefetch={false}>Newer</Link> : <span />}
          <span className="muted">Page {page} of {pages}</span>
          {page < pages ? <Link className="btn btn-sm" href={`/money?tab=transactions&${filterQuery}&page=${page + 1}`} prefetch={false}>Older</Link> : <span />}
        </nav>
      ) : null}
    </div>
  );
}
