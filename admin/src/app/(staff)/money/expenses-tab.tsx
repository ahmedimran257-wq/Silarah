import Link from "next/link";
import { ReceiptIndianRupee } from "lucide-react";
import { SubmitButton } from "@/components/client-ui";
import { EmptyState } from "@/components/ui";
import { copyRecurringExpenses, deleteFinanceExpense, saveFinanceExpense } from "@/app/(staff)/actions";
import {
  expenseCategories, getFinanceExpenses, inr, money, paymentMethods, recurringLabels, todayIst,
  type DateRange, type FinanceExpense, type FinanceOverview,
} from "@/lib/finance";
import type { MoneyParams } from "./page";

// Common Silarah bills, so the owner can pick instead of typing.
const knownVendors = [
  "Stream (voice calls)", "Supabase", "Cloudflare", "Brevo", "RevenueCat", "Google Play developer account",
  "Google Workspace", "Domain renewal", "Firebase", "Chartered accountant", "Bank charges",
];

export async function ExpensesTab({
  range, overview, params, returnTo, rangeQuery,
}: {
  range: DateRange;
  overview: FinanceOverview | null;
  params: MoneyParams;
  returnTo: string;
  rangeQuery: string;
}) {
  let expenses: FinanceExpense[] | null = null;
  try {
    expenses = await getFinanceExpenses(range.from, range.to);
  } catch {
    expenses = null;
  }
  const editing = params.edit ? expenses?.find((row) => row.id === params.edit) ?? null : null;
  const today = todayIst();
  const thisMonth = `${today.slice(0, 7)}-01`;
  const total = expenses?.reduce((sum, row) => sum + Number(row.amount_inr), 0) ?? 0;
  const gst = expenses?.reduce((sum, row) => sum + Number(row.gst_paid_inr), 0) ?? 0;

  return (
    <div className="stack-lg">
      <div className="split">
        <section className="card" id="cost-form">
          <div className="card-head">
            <h2>{editing ? `Change “${editing.vendor}”` : "Add a cost"}</h2>
            {editing ? <Link className="link" href={`/money?tab=expenses&${rangeQuery}`} prefetch={false}>Cancel</Link> : null}
          </div>
          <form action={saveFinanceExpense} className="card-body stack">
            <input type="hidden" name="id" value={editing?.id ?? ""} />
            <input type="hidden" name="returnTo" value={returnTo} />
            <div className="form-grid">
              <label className="field">Date paid
                <input type="date" name="spentOn" className="input" required defaultValue={editing?.spent_on ?? today} />
              </label>
              <label className="field">Who you paid
                <input name="vendor" className="input" required minLength={2} maxLength={120} list="money-vendors" defaultValue={editing?.vendor ?? ""} placeholder="e.g. Supabase" />
                <datalist id="money-vendors">{knownVendors.map((vendor) => <option key={vendor} value={vendor} />)}</datalist>
              </label>
              <label className="field">Category
                <select name="category" className="select" defaultValue={editing?.category ?? "hosting_database"}>
                  {Object.entries(expenseCategories).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
                </select>
              </label>
              <label className="field">Currency on the bill
                <select name="currency" className="select" defaultValue={editing?.currency ?? "INR"}>
                  {["INR", "USD", "EUR", "GBP", "AED", "SGD"].map((code) => <option key={code} value={code}>{code}</option>)}
                </select>
              </label>
              <label className="field">Amount on the bill
                <input type="number" name="amount" className="input" required min="0.01" step="0.01" defaultValue={editing?.amount ?? ""} placeholder="e.g. 25" />
              </label>
              <label className="field">Charged in rupees <small>for bills in other currencies: the amount on your card or bank statement, fees included</small>
                <input type="number" name="amountInr" className="input" min="0.01" step="0.01" defaultValue={editing && editing.currency !== "INR" ? editing.amount_inr : ""} placeholder="e.g. 2190" />
              </label>
              <label className="field">GST on the bill <small>in rupees, if the invoice shows it</small>
                <input type="number" name="gstPaid" className="input" min="0" step="0.01" defaultValue={editing?.gst_paid_inr ?? 0} />
              </label>
              <label className="field">Paid by
                <select name="paymentMethod" className="select" defaultValue={editing?.payment_method ?? "card"}>
                  {Object.entries(paymentMethods).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
                </select>
              </label>
              <label className="field">Repeats
                <select name="recurring" className="select" defaultValue={editing?.recurring ?? "none"}>
                  {Object.entries(recurringLabels).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
                </select>
              </label>
              <label className="field">Invoice or receipt number
                <input name="invoiceRef" className="input" maxLength={120} defaultValue={editing?.invoice_ref ?? ""} />
              </label>
              <label className="field span-all">Note
                <input name="description" className="input" maxLength={500} defaultValue={editing?.description ?? ""} placeholder="e.g. Pro plan for November" />
              </label>
            </div>
            <div className="form-actions">
              <SubmitButton className="btn btn-primary">{editing ? "Save changes" : "Add cost"}</SubmitButton>
            </div>
          </form>
        </section>

        <aside className="stack">
          <section className="card card-pad stack">
            <h2 className="section-title">This period</h2>
            <dl className="kv">
              <div><dt>Costs</dt><dd>{inr(total)}</dd></div>
              <div><dt>GST paid on costs</dt><dd>{inr(gst)}</dd></div>
              <div><dt>Monthly running cost</dt><dd>{inr(overview?.running_costs.monthly ?? 0)}</dd></div>
              <div><dt>Bills recorded</dt><dd>{expenses?.length ?? 0}</dd></div>
            </dl>
          </section>
          <section className="card card-pad stack">
            <h2 className="section-title">New month?</h2>
            <p className="muted">Copy last month&apos;s “Every month” bills into this month in one step, then correct any amount that changed.</p>
            <form action={copyRecurringExpenses}>
              <input type="hidden" name="month" value={thisMonth} />
              <input type="hidden" name="returnTo" value={returnTo} />
              <SubmitButton className="btn">Copy monthly bills to this month</SubmitButton>
            </form>
          </section>
          <section className="notice info">
            <span>Keep every invoice. If you register for GST later, the GST on business bills can usually be claimed back (input tax credit); your accountant will confirm which ones.</span>
          </section>
        </aside>
      </div>

      <section className="card">
        <div className="card-head"><h2>Costs in {range.label}</h2></div>
        {!expenses ? (
          <EmptyState icon={ReceiptIndianRupee} title="Costs could not be loaded">Refresh the page.</EmptyState>
        ) : expenses.length === 0 ? (
          <EmptyState icon={ReceiptIndianRupee} title="No costs in this period">Add your first bill with the form above.</EmptyState>
        ) : (
          <div className="table-wrap">
            <table className="table">
              <thead>
                <tr><th>Date</th><th>Who</th><th>Category</th><th className="right">On the bill</th><th className="right">In rupees</th><th className="right">GST</th><th>Repeats</th><th className="right">Actions</th></tr>
              </thead>
              <tbody>
                {expenses.map((row) => (
                  <tr key={row.id}>
                    <td className="num">{row.spent_on}</td>
                    <td><span className="cell-main">{row.vendor}</span><span className="cell-sub">{[row.description, row.invoice_ref ? `Invoice ${row.invoice_ref}` : null, paymentMethods[row.payment_method]].filter(Boolean).join(" · ")}</span></td>
                    <td>{expenseCategories[row.category] ?? row.category}</td>
                    <td className="right num">{money(row.amount, row.currency)}</td>
                    <td className="right num"><strong>{inr(row.amount_inr, true)}</strong></td>
                    <td className="right num">{Number(row.gst_paid_inr) ? inr(row.gst_paid_inr, true) : "—"}</td>
                    <td>{recurringLabels[row.recurring] ?? row.recurring}</td>
                    <td className="right">
                      <div className="row" style={{ justifyContent: "flex-end" }}>
                        <Link className="btn btn-sm btn-ghost" href={`/money?tab=expenses&${rangeQuery}&edit=${row.id}#cost-form`} prefetch={false}>Change</Link>
                        <details className="disclosure">
                          <summary className="btn btn-sm btn-ghost">Remove</summary>
                          <form action={deleteFinanceExpense} className="popover-form">
                            <input type="hidden" name="id" value={row.id} />
                            <input type="hidden" name="returnTo" value={returnTo} />
                            <label className="field">Reason
                              <input name="reason" className="input" required minLength={5} maxLength={500} placeholder="e.g. Entered twice" />
                            </label>
                            <SubmitButton className="btn btn-sm btn-danger">Remove cost</SubmitButton>
                          </form>
                        </details>
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
              <tfoot>
                <tr><td colSpan={4}><strong>Total</strong></td><td className="right num"><strong>{inr(total, true)}</strong></td><td className="right num">{inr(gst, true)}</td><td colSpan={2} /></tr>
              </tfoot>
            </table>
          </div>
        )}
      </section>
    </div>
  );
}
