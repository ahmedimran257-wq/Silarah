import "server-only";

import { createClient } from "@/lib/supabase/server";

// Money page (migration 348). Every read goes through a super-admin RPC; the
// database checks the role and two-factor sign-in again.

export type FinanceSettings = {
  gst_registered: boolean;
  gst_registered_from: string | null;
  gstin: string | null;
  gst_rate: number;
  gst_threshold_inr: number;
  gst_warning_inr: number;
  store_fee_percent: number;
  fy_start_month: number;
  updated_at: string;
};

export type FinanceTotals = {
  gross_sales: number;
  refunds: number;
  net_sales: number;
  premium_sales: number;
  pack_sales: number;
  store_fees: number;
  store_tax: number;
  expected_proceeds: number;
  gst_due: number;
  transactions: number;
  new_subscriptions: number;
  renewals: number;
  pack_sales_count: number;
  refunds_count: number;
  paying_members: number;
  estimated_rows: number;
  expenses: number;
  expenses_gst: number;
  payouts: number;
};

export type FinanceMonth = {
  month: string;
  premium: number;
  packs: number;
  refunds: number;
  net_sales: number;
  store_fees: number;
  store_tax: number;
  expected_proceeds: number;
  gst_due: number;
  expenses: number;
  expenses_gst: number;
  payouts: number;
  profit: number;
  new_subscriptions: number;
  renewals: number;
  pack_sales_count: number;
  refunds_count: number;
  paying_members: number;
};

export type FinanceOverview = {
  range: { from: string; to: string; include_sandbox: boolean };
  settings: FinanceSettings;
  totals: FinanceTotals;
  other_currencies: { currency: string; net_sales: number; transactions: number }[];
  monthly: FinanceMonth[];
  products: { product_id: string; label: string; kind: string; sales: number; gross: number; refunds: number; net: number }[];
  expense_categories: { category: string; total: number; gst: number; count: number }[];
  running_costs: {
    monthly: number;
    items: { vendor: string; category: string; recurring: string; amount_inr: number; last_paid: string }[];
  };
  gst_tracker: {
    fy_start: string;
    fy_end: string;
    fy_turnover: number;
    rolling_12m_turnover: number;
    last_3m_average: number;
    threshold: number;
    warning: number;
    registered: boolean;
  };
  subscribers: { dayPasses?: number; active: number; grace: number; by_plan: Record<string, number>; mrr_estimate: number };
  reconciliation: { month: string; expected: number; received: number; difference: number; payout_count: number }[];
  data_quality: {
    pass_review?: number;
    excluded: number;
    sandbox: number;
    estimated: number;
    unknown_environment: number;
    unclaimed_packs: number;
    first_recorded: string | null;
    last_recorded: string | null;
  };
};

export type FinanceTransaction = {
  pass_review?: boolean;
  id: string;
  occurred_at: string;
  kind: string;
  product_kind: string;
  product_id: string | null;
  label: string | null;
  user_id: string | null;
  member_name: string | null;
  currency: string;
  amount: number;
  store_tax_rate: number | null;
  store_commission_rate: number | null;
  expected_proceeds: number;
  store: string | null;
  environment: string | null;
  country_code: string | null;
  period_type: string | null;
  renewal_number: number | null;
  offer_code: string | null;
  transaction_id: string | null;
  provider_event_id: string;
  source: string;
  is_estimated: boolean;
  estimate_note: string | null;
  excluded: boolean;
  excluded_reason: string | null;
  excluded_at: string | null;
};

export type FinanceExpense = {
  id: string;
  spent_on: string;
  vendor: string;
  category: string;
  description: string | null;
  currency: string;
  amount: number;
  amount_inr: number;
  gst_paid_inr: number;
  invoice_ref: string | null;
  payment_method: string;
  recurring: string;
  created_at: string;
  updated_at: string;
};

export type FinancePayout = {
  id: string;
  received_on: string;
  source: string;
  period_month: string;
  amount_inr: number;
  reference: string | null;
  note: string | null;
  created_at: string;
};

async function call<T>(name: string, args: Record<string, unknown>): Promise<T> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc(name, args);
  if (error) throw new Error(`Silarah data request ${name} failed.`);
  return data as T;
}

export const getFinanceOverview = (from: string, to: string, includeSandbox: boolean) =>
  call<FinanceOverview>("admin_finance_overview", { p_from: from, p_to: to, p_include_sandbox: includeSandbox });

export const getFinanceTransactions = (args: {
  from: string;
  to: string;
  kind: string | null;
  query: string | null;
  includeSandbox: boolean;
  limit: number;
  offset: number;
}) =>
  call<{ total: number; sum: number; rows: FinanceTransaction[] }>("admin_finance_transactions", {
    p_from: args.from,
    p_to: args.to,
    p_kind: args.kind,
    p_query: args.query,
    p_include_sandbox: args.includeSandbox,
    p_limit: args.limit,
    p_offset: args.offset,
  });

export const getFinanceExpenses = (from: string, to: string) =>
  call<FinanceExpense[]>("admin_finance_expenses", { p_from: from, p_to: to });

export const getFinancePayouts = (from: string, to: string) =>
  call<FinancePayout[]>("admin_finance_payouts", { p_from: from, p_to: to });

// ---------------------------------------------------------------------------
// Labels and formatting
// ---------------------------------------------------------------------------

export const expenseCategories: Record<string, string> = {
  hosting_database: "Hosting and database",
  calling: "Voice calling",
  email_messaging: "Email and messaging",
  payments_billing: "Payments and billing tools",
  domain_website: "Domain and website",
  store_developer: "App store and developer accounts",
  software_tools: "Software and tools",
  marketing: "Marketing",
  legal_accounting: "Legal and accounting",
  devices_hardware: "Devices and hardware",
  bank_charges: "Bank and card charges",
  taxes_government: "Taxes and government fees",
  people_contractors: "People and contractors",
  other: "Other",
};

export const paymentMethods: Record<string, string> = {
  card: "Card",
  upi: "UPI",
  bank_transfer: "Bank transfer",
  cash: "Cash",
  store_deduction: "Deducted by store",
  other: "Other",
};

export const recurringLabels: Record<string, string> = {
  none: "One-off",
  monthly: "Every month",
  yearly: "Every year",
};

export const transactionKinds: Record<string, string> = {
  subscription_new: "New Premium",
  subscription_renewal: "Renewal",
  pack_sale: "Call pack",
  refund: "Refund",
  refund_reversed: "Refund reversed",
};

export const transactionFilters: Record<string, string> = {
  "": "Everything",
  premium: "Premium only",
  pass_review: "Check day pass refunds",
  call_pack: "Call packs only",
  subscription_new: "New Premium",
  subscription_renewal: "Renewals",
  pack_sale: "Call pack sales",
  refund: "Refunds",
  refund_reversed: "Refunds reversed",
  estimated: "Estimated amounts",
  excluded: "Left out of totals",
};

export const monthNames = [
  "January", "February", "March", "April", "May", "June",
  "July", "August", "September", "October", "November", "December",
];

const rupees0 = new Intl.NumberFormat("en-IN", { style: "currency", currency: "INR", maximumFractionDigits: 0 });
const rupees2 = new Intl.NumberFormat("en-IN", { style: "currency", currency: "INR", minimumFractionDigits: 2, maximumFractionDigits: 2 });

/** ₹1,23,456 (Indian grouping). Whole rupees unless exact is asked for. */
export function inr(value: number | string | null | undefined, exact = false) {
  const number = Number(value ?? 0);
  if (!Number.isFinite(number)) return "—";
  return (exact ? rupees2 : rupees0).format(exact ? number : Math.round(number));
}

export function money(value: number | string, currency: string, exact = true) {
  if (currency === "INR") return inr(value, exact);
  const number = Number(value);
  if (!/^[A-Z]{3}$/.test(currency)) return `${number.toFixed(2)} ${currency}`;
  return number.toLocaleString("en-IN", { style: "currency", currency, minimumFractionDigits: 2 });
}

/** Short form for chart labels: ₹1.2L, ₹3.4Cr, ₹950. */
export function inrShort(value: number) {
  const abs = Math.abs(value);
  const sign = value < 0 ? "−" : "";
  if (abs >= 1e7) return `${sign}₹${(abs / 1e7).toFixed(abs >= 1e8 ? 0 : 1)}Cr`;
  if (abs >= 1e5) return `${sign}₹${(abs / 1e5).toFixed(abs >= 1e6 ? 0 : 1)}L`;
  if (abs >= 1e3) return `${sign}₹${(abs / 1e3).toFixed(abs >= 1e4 ? 0 : 1)}K`;
  return `${sign}₹${Math.round(abs)}`;
}

export function percent(value: number | null | undefined, digits = 1) {
  if (value === null || value === undefined || !Number.isFinite(Number(value))) return "—";
  return `${(Number(value) * 100).toFixed(digits)}%`;
}

export function monthLabel(isoDate: string, long = false) {
  const [year, month] = isoDate.split("-").map(Number);
  const name = monthNames[(month ?? 1) - 1] ?? "";
  return long ? `${name} ${year}` : `${name.slice(0, 3)} ${String(year).slice(2)}`;
}

// ---------------------------------------------------------------------------
// Date ranges (Indian calendar days)
// ---------------------------------------------------------------------------

const isoDay = /^\d{4}-\d{2}-\d{2}$/;

export function todayIst(now = new Date()) {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata", year: "numeric", month: "2-digit", day: "2-digit" }).format(now);
}

function iso(year: number, month: number, day: number) {
  const date = new Date(Date.UTC(year, month - 1, day));
  return date.toISOString().slice(0, 10);
}

function lastDay(year: number, month: number) {
  return new Date(Date.UTC(year, month, 0)).getUTCDate();
}

export function financialYear(day: string, startMonth = 4) {
  const [year, month] = day.split("-").map(Number);
  const startYear = month >= startMonth ? year : year - 1;
  const endMonth = startMonth === 1 ? 12 : startMonth - 1;
  const endYear = startMonth === 1 ? startYear : startYear + 1;
  return {
    from: iso(startYear, startMonth, 1),
    to: iso(endYear, endMonth, lastDay(endYear, endMonth)),
    label: startMonth === 1 ? `${startYear}` : `FY ${startYear}–${String(endYear).slice(2)}`,
  };
}

export const rangePresets: Record<string, string> = {
  this_month: "This month",
  last_month: "Last month",
  this_quarter: "This quarter",
  this_fy: "This financial year",
  last_fy: "Last financial year",
  last_12m: "Last 12 months",
  all: "Since launch",
  custom: "Choose dates",
};

export type DateRange = { preset: string; from: string; to: string; label: string };

/** Turns ?range=&from=&to= into a checked range. Defaults to this financial year. */
export function resolveRange(params: { range?: string; from?: string; to?: string }, fyStartMonth = 4, now = new Date()): DateRange {
  const today = todayIst(now);
  const [year, month] = today.split("-").map(Number);
  const preset = params.range && params.range in rangePresets ? params.range : "this_fy";
  switch (preset) {
    case "this_month":
      return { preset, from: iso(year, month, 1), to: iso(year, month, lastDay(year, month)), label: monthLabel(today, true) };
    case "last_month": {
      const y = month === 1 ? year - 1 : year;
      const m = month === 1 ? 12 : month - 1;
      return { preset, from: iso(y, m, 1), to: iso(y, m, lastDay(y, m)), label: monthLabel(iso(y, m, 1), true) };
    }
    case "this_quarter": {
      // Indian quarters follow the financial year: Apr–Jun, Jul–Sep, Oct–Dec, Jan–Mar.
      const offset = (month - fyStartMonth + 12) % 12;
      const startMonthIndex = month - (offset % 3);
      const startYear = startMonthIndex < 1 ? year - 1 : year;
      const startMonth = startMonthIndex < 1 ? startMonthIndex + 12 : startMonthIndex;
      const endMonthRaw = startMonth + 2;
      const endYear = endMonthRaw > 12 ? startYear + 1 : startYear;
      const endMonth = endMonthRaw > 12 ? endMonthRaw - 12 : endMonthRaw;
      return { preset, from: iso(startYear, startMonth, 1), to: iso(endYear, endMonth, lastDay(endYear, endMonth)), label: "This quarter" };
    }
    case "last_fy": {
      const current = financialYear(today, fyStartMonth);
      const previousDay = iso(Number(current.from.slice(0, 4)) - 1, fyStartMonth, 1);
      const fy = financialYear(previousDay, fyStartMonth);
      return { preset, from: fy.from, to: fy.to, label: fy.label };
    }
    case "last_12m": {
      const y = month === 12 ? year : year - 1;
      const m = month === 12 ? 1 : month + 1;
      return { preset, from: iso(y, m, 1), to: iso(year, month, lastDay(year, month)), label: "Last 12 months" };
    }
    case "all":
      return { preset, from: "2026-06-01", to: iso(year, month, lastDay(year, month)), label: "Since launch" };
    case "custom": {
      const from = params.from && isoDay.test(params.from) ? params.from : null;
      const to = params.to && isoDay.test(params.to) ? params.to : null;
      if (from && to && from <= to && Date.parse(to) - Date.parse(from) <= 1830 * 86_400_000) {
        return { preset, from, to, label: `${from} to ${to}` };
      }
      break;
    }
  }
  const fy = financialYear(today, fyStartMonth);
  return { preset: "this_fy", from: fy.from, to: fy.to, label: fy.label };
}
