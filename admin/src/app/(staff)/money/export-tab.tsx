import type { DateRange } from "@/lib/finance";

const exports = [
  {
    type: "monthly",
    title: "Monthly summary",
    detail: "One line per month: Premium and call-pack sales, refunds, Google's fee, expected and received payouts, costs, GST and profit before income tax. Start here.",
  },
  {
    type: "transactions",
    title: "Every payment and refund",
    detail: "Date and time (Indian time), product, amount, store tax and fee, expected payout, GST inside the price, Google order ID and member ID. No names or emails.",
  },
  {
    type: "expenses",
    title: "Costs",
    detail: "Date, who you paid, category, amount on the bill, rupees charged, GST on the invoice, invoice number and how you paid.",
  },
  {
    type: "payouts",
    title: "Payouts received",
    detail: "Each Google payout: date it reached the bank, the month it is for, amount and reference.",
  },
];

export function ExportTab({ range }: { range: DateRange }) {
  return (
    <div className="stack">
      <div className="notice info">
        <span>
          Spreadsheets for your chartered accountant for <strong>{range.label}</strong> ({range.from} to {range.to}); change the
          period above to export another. They open in Excel or Google Sheets. Every export is recorded in the audit trail
          with its purpose. Send them together with Google Play&apos;s monthly earnings report (Play Console → Download
          reports → Financial).
        </span>
      </div>
      <div className="grid-2">
        {exports.map((item) => (
          <section className="card" key={item.type}>
            <div className="card-head"><h2>{item.title}</h2></div>
            <form action="/api/finance-export" method="post" className="card-body stack">
              <input type="hidden" name="type" value={item.type} />
              <input type="hidden" name="from" value={range.from} />
              <input type="hidden" name="to" value={range.to} />
              <p className="muted">{item.detail}</p>
              <label className="field">Purpose (recorded in the audit trail)
                <input name="purpose" className="input" required minLength={12} maxLength={300} defaultValue={`Bookkeeping for ${range.label}`} />
              </label>
              <div className="form-actions"><button type="submit" className="btn btn-primary">Download spreadsheet</button></div>
            </form>
          </section>
        ))}
      </div>
    </div>
  );
}
