import Link from "next/link";
import {
  AlertTriangle, ArrowDownLeft, Banknote, CalendarClock, Info, Landmark, PhoneCall, ReceiptIndianRupee,
  RotateCcw, TrendingUp, Users, Wallet,
} from "lucide-react";
import { EmptyState, Stat, formatDateTime } from "@/components/ui";
import {
  expenseCategories, inr, inrShort, monthLabel, recurringLabels, type FinanceOverview,
} from "@/lib/finance";

export function gstStatus(overview: FinanceOverview) {
  const g = overview.gst_tracker;
  const turnover = Math.max(g.fy_turnover, g.rolling_12m_turnover);
  if (g.registered) return { tone: "ok", turnover, text: "GST registered" } as const;
  if (turnover >= g.threshold) return { tone: "danger", turnover, text: "Over the GST limit — register now" } as const;
  if (turnover >= g.warning) return { tone: "warn", turnover, text: "Close to the GST limit" } as const;
  return { tone: "ok", turnover, text: "Below the GST limit" } as const;
}

export function OverviewTab({ overview, rangeQuery }: { overview: FinanceOverview; rangeQuery: string }) {
  const t = overview.totals;
  const s = overview.settings;
  const dq = overview.data_quality;
  const passReviews = dq.pass_review ?? 0;
  const profit = t.expected_proceeds - t.gst_due - t.expenses;
  const gst = gstStatus(overview);
  const months = overview.monthly;
  const chartMax = Math.max(1, ...months.map((m) => Math.max(m.net_sales, m.expenses, m.expected_proceeds)));
  const arppu = t.paying_members > 0 ? t.net_sales / t.paying_members : 0;
  const refundRate = t.gross_sales > 0 ? t.refunds / t.gross_sales : 0;
  const lastReconciled = overview.reconciliation.find((row) => row.expected !== 0 || row.received !== 0);

  return (
    <div className="stack-lg">
      <div className="stack">
        {gst.tone !== "ok" ? (
          <div className={`notice ${gst.tone}`}>
            <AlertTriangle size={18} aria-hidden="true" />
            <span>
              <strong>{gst.text}.</strong> Sales this financial year: {inr(overview.gst_tracker.fy_turnover)} (last 12 months {inr(overview.gst_tracker.rolling_12m_turnover)}).
              Registration is needed from {inr(overview.gst_tracker.threshold)} a year. <Link className="link" href={`/money?tab=tax&${rangeQuery}`} prefetch={false}>What to do</Link>
            </span>
          </div>
        ) : null}
        {passReviews > 0 ? (
          <div className="notice warn">
            <AlertTriangle size={18} aria-hidden="true" />
            <span>
              {passReviews === 1 ? "One day pass needs a refund check." : `${passReviews} day passes need a refund check.`}
              {" "}Google Play confirmation is pending or the records disagree. Check the orders before closing the books.{" "}
              <Link className="link" href={`/money?tab=transactions&kind=pass_review&${rangeQuery}`} prefetch={false}>Review orders</Link>
            </span>
          </div>
        ) : null}
        {dq.estimated > 0 ? (
          <div className="notice info">
            <Info size={18} aria-hidden="true" />
            <span>{dq.estimated} older {dq.estimated === 1 ? "payment uses" : "payments use"} the list price because the real amount was not stored before 30 Nov 2026. Google Play&apos;s earnings report has the exact figures.</span>
          </div>
        ) : null}
        {dq.unclaimed_packs > 0 ? (
          <div className="notice warn">
            <AlertTriangle size={18} aria-hidden="true" />
            <span>{dq.unclaimed_packs} paid call {dq.unclaimed_packs === 1 ? "pack is" : "packs are"} waiting for a member. <Link className="link" href="/calls?tab=packs" prefetch={false}>Open voice calls</Link></span>
          </div>
        ) : null}
      </div>

      <section className="stack">
        <h2 className="section-title">Money in</h2>
        <div className="stat-grid">
          <Stat label="Members paid" value={inr(t.gross_sales)} icon={Wallet} hint={`${t.transactions.toLocaleString("en-IN")} payments`} />
          <Stat label="Refunded" value={inr(t.refunds)} icon={RotateCcw} hint={`${t.refunds_count} refunds · ${(refundRate * 100).toFixed(1)}% of sales`} tone={refundRate > 0.05 ? "alert" : undefined} />
          <Stat label="Net sales" value={inr(t.net_sales)} icon={TrendingUp} hint={`Premium ${inr(t.premium_sales)} · packs ${inr(t.pack_sales)}`} />
          <Stat label="Google's fee" value={inr(t.store_fees)} icon={Landmark} hint={t.store_tax > 0 ? `plus ${inr(t.store_tax)} tax kept by the store` : `estimated at ${s.store_fee_percent}%`} />
          <Stat label="Google should pay you" value={inr(t.expected_proceeds)} icon={ArrowDownLeft} hint={`received so far ${inr(t.payouts)}`} />
        </div>
      </section>

      <section className="stack">
        <h2 className="section-title">Money out and profit</h2>
        <div className="stat-grid">
          <Stat label="Running costs" value={inr(t.expenses)} icon={ReceiptIndianRupee} hint={t.expenses_gst > 0 ? `includes ${inr(t.expenses_gst)} GST` : "costs you recorded"} />
          <Stat label="GST to pay" value={s.gst_registered ? inr(t.gst_due) : "Not registered"} icon={Banknote} hint={s.gst_registered ? `${s.gst_rate}% inside your prices` : "nothing due below the limit"} />
          <Stat label="Profit" value={inr(profit)} icon={TrendingUp} tone={profit < 0 ? "alert" : "clear"} hint="before income tax" />
          <Stat label="Monthly running cost" value={inr(overview.running_costs.monthly)} icon={CalendarClock} hint="from costs marked monthly or yearly" />
        </div>
      </section>

      <section className="stack">
        <h2 className="section-title">Members</h2>
        <div className="stat-grid">
          <Stat label="Paid Premium now" value={overview.subscribers.active + (overview.subscribers.dayPasses ?? 0)} icon={Users} hint={`${overview.subscribers.active} recurring · ${overview.subscribers.dayPasses ?? 0} prepaid · ${overview.subscribers.grace} in grace separately`} href="/subscriptions" />
          <Stat label="Monthly recurring revenue" value={inr(overview.subscribers.mrr_estimate)} icon={TrendingUp} hint="Recurring plans only, excluding day passes" />
          <Stat label="New Premium" value={t.new_subscriptions} icon={Users} hint={`${t.renewals} renewals`} />
          <Stat label="Call packs sold" value={t.pack_sales_count} icon={PhoneCall} hint={inr(t.pack_sales)} />
          <Stat label="Paid per member" value={inr(arppu)} icon={Wallet} hint={`${t.paying_members} paying members`} />
        </div>
      </section>

      <section className="card">
        <div className="card-head">
          <h2>Month by month</h2>
          <span className="legend">
            <span><i className="swatch sales" />Net sales</span>
            <span><i className="swatch proceeds" />Google pays you</span>
            <span><i className="swatch costs" />Costs</span>
          </span>
        </div>
        <div className="card-body">
          <div className="bar-chart" role="img" aria-label="Net sales, store payout and costs for each month">
            {months.map((m) => (
              <div className="bar-row" key={m.month}>
                <span className="bar-month">{monthLabel(m.month)}</span>
                <div className="bar-stack">
                  <div className="bar-track"><span className="bar sales" style={{ width: `${Math.max(0, (m.net_sales / chartMax) * 100)}%` }} /></div>
                  <div className="bar-track"><span className="bar proceeds" style={{ width: `${Math.max(0, (m.expected_proceeds / chartMax) * 100)}%` }} /></div>
                  <div className="bar-track"><span className="bar costs" style={{ width: `${Math.max(0, (m.expenses / chartMax) * 100)}%` }} /></div>
                </div>
                <span className={`bar-value ${m.profit < 0 ? "is-negative" : ""}`}>{inrShort(m.profit)}</span>
              </div>
            ))}
          </div>
        </div>
        <div className="table-wrap">
          <table className="table">
            <thead>
              <tr>
                <th>Month</th><th className="right">Premium</th><th className="right">Call packs</th><th className="right">Refunds</th>
                <th className="right">Net sales</th><th className="right">Google&apos;s fee</th><th className="right">Google pays</th>
                <th className="right">Received</th><th className="right">Costs</th><th className="right">GST</th><th className="right">Profit</th>
              </tr>
            </thead>
            <tbody>
              {months.map((m) => (
                <tr key={m.month}>
                  <td><span className="cell-main">{monthLabel(m.month, true)}</span><span className="cell-sub">{m.new_subscriptions} new · {m.renewals} renewals · {m.pack_sales_count} packs</span></td>
                  <td className="right num">{inr(m.premium)}</td>
                  <td className="right num">{inr(m.packs)}</td>
                  <td className="right num">{m.refunds ? `−${inr(m.refunds)}` : inr(0)}</td>
                  <td className="right num"><strong>{inr(m.net_sales)}</strong></td>
                  <td className="right num">{inr(m.store_fees + m.store_tax)}</td>
                  <td className="right num">{inr(m.expected_proceeds)}</td>
                  <td className="right num">{inr(m.payouts)}</td>
                  <td className="right num">{inr(m.expenses)}</td>
                  <td className="right num">{inr(m.gst_due)}</td>
                  <td className={`right num ${m.profit < 0 ? "money-neg" : "money-pos"}`}><strong>{inr(m.profit)}</strong></td>
                </tr>
              ))}
            </tbody>
            <tfoot>
              <tr>
                <td><strong>Total</strong></td>
                <td className="right num">{inr(months.reduce((sum, m) => sum + m.premium, 0))}</td>
                <td className="right num">{inr(months.reduce((sum, m) => sum + m.packs, 0))}</td>
                <td className="right num">{t.refunds ? `−${inr(t.refunds)}` : inr(0)}</td>
                <td className="right num"><strong>{inr(t.net_sales)}</strong></td>
                <td className="right num">{inr(t.store_fees + t.store_tax)}</td>
                <td className="right num">{inr(t.expected_proceeds)}</td>
                <td className="right num">{inr(t.payouts)}</td>
                <td className="right num">{inr(t.expenses)}</td>
                <td className="right num">{inr(t.gst_due)}</td>
                <td className={`right num ${profit < 0 ? "money-neg" : "money-pos"}`}><strong>{inr(profit)}</strong></td>
              </tr>
            </tfoot>
          </table>
        </div>
      </section>

      <div className="grid-2">
        <section className="card">
          <div className="card-head"><h2>What sold</h2></div>
          {overview.products.length === 0 ? (
            <EmptyState icon={Wallet} title="No sales in this period">Payments appear here as soon as Google Play reports them.</EmptyState>
          ) : (
            <div className="table-wrap">
              <table className="table">
                <thead><tr><th>Product</th><th className="right">Sold</th><th className="right">Paid</th><th className="right">Refunded</th><th className="right">Net</th></tr></thead>
                <tbody>
                  {overview.products.map((p) => (
                    <tr key={`${p.product_id}-${p.kind}`}>
                      <td>{p.label}</td>
                      <td className="right num">{p.sales}</td>
                      <td className="right num">{inr(p.gross)}</td>
                      <td className="right num">{p.refunds ? `−${inr(p.refunds)}` : "—"}</td>
                      <td className="right num"><strong>{inr(p.net)}</strong></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>

        <section className="card">
          <div className="card-head">
            <h2>Where costs went</h2>
            <Link className="link" href={`/money?tab=expenses&${rangeQuery}`} prefetch={false}>Add a cost</Link>
          </div>
          <div className="card-body">
            {overview.expense_categories.length === 0 ? (
              <EmptyState icon={ReceiptIndianRupee} title="No costs recorded">Add Stream, Supabase, domain and other bills under Costs to see your real profit.</EmptyState>
            ) : (
              <div className="meter-list">
                {overview.expense_categories.map((c) => (
                  <div className="meter-row" key={c.category}>
                    <div><span>{expenseCategories[c.category] ?? c.category} <small className="faint">· {c.count}</small></span><strong>{inr(c.total)}</strong></div>
                    <progress className="meter" max={Math.max(1, t.expenses)} value={c.total} />
                  </div>
                ))}
              </div>
            )}
          </div>
        </section>
      </div>

      <div className="grid-2">
        <section className="card">
          <div className="card-head"><h2>Running costs</h2><span className="muted">{inr(overview.running_costs.monthly)} a month</span></div>
          {overview.running_costs.items.length === 0 ? (
            <EmptyState icon={CalendarClock} title="No repeating costs">Mark a cost as “Every month” or “Every year” to track your monthly running cost.</EmptyState>
          ) : (
            <div className="table-wrap">
              <table className="table">
                <thead><tr><th>Who you pay</th><th>How often</th><th>Last paid</th><th className="right">Amount</th></tr></thead>
                <tbody>
                  {overview.running_costs.items.map((item) => (
                    <tr key={`${item.vendor}-${item.recurring}`}>
                      <td><span className="cell-main">{item.vendor}</span><span className="cell-sub">{expenseCategories[item.category] ?? item.category}</span></td>
                      <td>{recurringLabels[item.recurring] ?? item.recurring}</td>
                      <td className="num">{item.last_paid}</td>
                      <td className="right num">{inr(item.amount_inr)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>

        <section className="card">
          <div className="card-head"><h2>Book health</h2></div>
          <div className="card-body">
            <dl className="kv">
              <div><dt>Payout check</dt><dd>{lastReconciled ? `${monthLabel(lastReconciled.month, true)}: ${lastReconciled.difference === 0 ? "matches" : `${inr(lastReconciled.difference)} difference`}` : "No payouts yet"}</dd></div>
              <div><dt>Test purchases</dt><dd>{dq.sandbox} {overview.range.include_sandbox ? "(included)" : "(left out)"}</dd></div>
              <div><dt>Left out by you</dt><dd>{dq.excluded}</dd></div>
              <div><dt>Estimated amounts</dt><dd>{dq.estimated}</dd></div>
              <div><dt>Environment unknown</dt><dd>{dq.unknown_environment}</dd></div>
              <div><dt>First payment</dt><dd>{formatDateTime(dq.first_recorded)}</dd></div>
              <div><dt>Latest payment</dt><dd>{formatDateTime(dq.last_recorded)}</dd></div>
              {overview.other_currencies.length > 0 ? (
                <div><dt>Other currencies (not in totals)</dt><dd>{overview.other_currencies.map((c) => `${c.currency} ${c.net_sales}`).join(", ")}</dd></div>
              ) : null}
            </dl>
          </div>
        </section>
      </div>
    </div>
  );
}
