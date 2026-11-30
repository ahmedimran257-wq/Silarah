import Link from "next/link";
import { NoAccess, PageHeader } from "@/components/ui";
import { requireArea } from "@/lib/auth";
import { getFinanceOverview, rangePresets, resolveRange, todayIst, type FinanceOverview } from "@/lib/finance";
import { OverviewTab } from "./overview-tab";
import { TransactionsTab } from "./transactions-tab";
import { ExpensesTab } from "./expenses-tab";
import { PayoutsTab } from "./payouts-tab";
import { TaxTab } from "./tax-tab";
import { ExportTab } from "./export-tab";

// Silarah's books (migration 348): what members paid, what the store keeps,
// what reached the bank, running costs, GST and spreadsheets for the
// accountant. Super admins only.

export const metadata = { title: "Money" };
export const dynamic = "force-dynamic";

const tabs = ["overview", "transactions", "expenses", "payouts", "tax", "export"] as const;
type Tab = (typeof tabs)[number];
const tabLabels: Record<Tab, string> = {
  overview: "Overview",
  transactions: "Payments",
  expenses: "Costs",
  payouts: "Payouts",
  tax: "GST and tax",
  export: "Export for CA",
};

export type MoneyParams = {
  tab?: string;
  range?: string;
  from?: string;
  to?: string;
  sandbox?: string;
  kind?: string;
  q?: string;
  page?: string;
  edit?: string;
};

export default async function MoneyPage({ searchParams }: { searchParams: Promise<MoneyParams> }) {
  const { allowed } = await requireArea("money");
  if (!allowed) return <NoAccess area="Money" />;
  const params = await searchParams;
  const tab: Tab = tabs.find((key) => key === params.tab) ?? "overview";
  const includeSandbox = params.sandbox === "1";

  // The financial year start lives in the settings, so read them once with
  // a default range, then resolve the range the owner asked for.
  let overview: FinanceOverview | null = null;
  let range = resolveRange(params);
  try {
    overview = await getFinanceOverview(range.from, range.to, includeSandbox);
    const fyStart = overview.settings.fy_start_month;
    if (fyStart !== 4) {
      range = resolveRange(params, fyStart);
      overview = await getFinanceOverview(range.from, range.to, includeSandbox);
    }
  } catch {
    overview = null;
  }

  const query = new URLSearchParams();
  query.set("range", range.preset);
  if (range.preset === "custom") {
    query.set("from", range.from);
    query.set("to", range.to);
  }
  if (includeSandbox) query.set("sandbox", "1");
  const rangeQuery = query.toString();
  const returnTo = `/money?tab=${tab}&${rangeQuery}`;

  return (
    <div className="stack-lg">
      <PageHeader
        eyebrow="Business"
        title="Money"
        lede="Every payment and refund from Google Play is booked automatically. Add your running costs and what Google pays into your bank, and this page keeps the books: profit, GST, the payout check and spreadsheets for your accountant. Amounts are in rupees and dates in Indian time."
      />

      <form className="card card-pad money-range" method="get" action="/money">
        <input type="hidden" name="tab" value={tab} />
        <div className="form-grid">
          <label className="field">Period
            <select name="range" className="select" defaultValue={range.preset}>
              {Object.entries(rangePresets).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
          <label className="field">From <small>for “Choose dates”</small>
            <input type="date" name="from" className="input" defaultValue={range.from} max={todayIst()} />
          </label>
          <label className="field">To
            <input type="date" name="to" className="input" defaultValue={range.to} />
          </label>
          <label className="check-row money-check">
            <input type="checkbox" name="sandbox" value="1" defaultChecked={includeSandbox} />
            <span>Include test purchases (sandbox)</span>
          </label>
        </div>
        <div className="row-between">
          <span className="muted">Showing <strong>{range.label}</strong> · {range.from} to {range.to}</span>
          <button type="submit" className="btn btn-primary">Show</button>
        </div>
      </form>

      <nav className="tabs" aria-label="Money areas">
        {tabs.map((key) => (
          <Link
            key={key}
            href={`/money?tab=${key}&${rangeQuery}`}
            prefetch={false}
            className={`tab${key === tab ? " is-active" : ""}`}
            aria-current={key === tab ? "page" : undefined}
          >
            {tabLabels[key]}
          </Link>
        ))}
      </nav>

      {!overview ? (
        <div className="notice danger">The money figures could not be loaded. Refresh the page; if it keeps failing, check System health.</div>
      ) : null}

      {overview && tab === "overview" ? <OverviewTab overview={overview} rangeQuery={rangeQuery} /> : null}
      {tab === "transactions" ? (
        <TransactionsTab range={range} includeSandbox={includeSandbox} params={params} rangeQuery={rangeQuery} returnTo={returnTo} />
      ) : null}
      {tab === "expenses" ? <ExpensesTab range={range} overview={overview} params={params} returnTo={returnTo} rangeQuery={rangeQuery} /> : null}
      {tab === "payouts" ? <PayoutsTab range={range} overview={overview} params={params} returnTo={returnTo} rangeQuery={rangeQuery} /> : null}
      {overview && tab === "tax" ? <TaxTab overview={overview} returnTo={returnTo} /> : null}
      {tab === "export" ? <ExportTab range={range} /> : null}
    </div>
  );
}
