import { AlertTriangle, CheckCircle2, Info } from "lucide-react";
import { SubmitButton } from "@/components/client-ui";
import { formatDateTime } from "@/components/ui";
import { updateFinanceSettings } from "@/app/(staff)/actions";
import { inr, monthLabel, monthNames, type FinanceOverview } from "@/lib/finance";
import { gstStatus } from "./overview-tab";

export function TaxTab({ overview, returnTo }: { overview: FinanceOverview; returnTo: string }) {
  const g = overview.gst_tracker;
  const s = overview.settings;
  const t = overview.totals;
  const status = gstStatus(overview);
  const headroom = Math.max(0, g.threshold - status.turnover);
  const monthsLeft = g.last_3m_average > 0 ? Math.floor(headroom / g.last_3m_average) : null;
  const meterClass = status.tone === "danger" ? " is-danger" : status.tone === "warn" ? " is-warning" : "";
  const outputGst = t.gst_due;
  const inputGst = s.gst_registered ? t.expenses_gst : 0;
  const Icon = status.tone === "ok" ? CheckCircle2 : AlertTriangle;

  return (
    <div className="stack-lg">
      <div className={`notice ${status.tone}`}>
        <Icon size={18} aria-hidden="true" />
        <span>
          <strong>{status.text}.</strong>{" "}
          {s.gst_registered
            ? `Registered from ${s.gst_registered_from}${s.gstin ? ` (GSTIN ${s.gstin})` : ""}. ${s.gst_rate}% of every sale since then is GST you owe the government.`
            : status.tone === "ok"
              ? `You have ${inr(headroom)} of sales left before registration is needed${monthsLeft !== null ? ` — about ${monthsLeft} ${monthsLeft === 1 ? "month" : "months"} at the recent pace` : ""}.`
              : "Talk to a chartered accountant this week. Registration is due within 30 days of crossing the limit."}
        </span>
      </div>

      <div className="grid-2">
        <section className="card">
          <div className="card-head"><h2>GST limit tracker</h2><span className="muted">{monthLabel(g.fy_start, true)} – {monthLabel(g.fy_end, true)}</span></div>
          <div className="card-body meter-list">
            <div className={`meter-row${meterClass}`}>
              <div><span>Sales this financial year</span><strong>{inr(g.fy_turnover)}</strong></div>
              <progress className="meter" max={g.threshold} value={Math.min(g.fy_turnover, g.threshold)} />
            </div>
            <div className={`meter-row${meterClass}`}>
              <div><span>Sales in the last 12 months</span><strong>{inr(g.rolling_12m_turnover)}</strong></div>
              <progress className="meter" max={g.threshold} value={Math.min(g.rolling_12m_turnover, g.threshold)} />
            </div>
            <dl className="kv">
              <div><dt>Registration limit</dt><dd>{inr(g.threshold)} a year</dd></div>
              <div><dt>Early warning at</dt><dd>{inr(g.warning)}</dd></div>
              <div><dt>Recent monthly sales</dt><dd>{inr(g.last_3m_average)} <small className="faint">(3-month average)</small></dd></div>
              <div><dt>Left before the limit</dt><dd>{inr(headroom)}</dd></div>
            </dl>
          </div>
        </section>

        <section className="card">
          <div className="card-head"><h2>GST for {overview.range.from} to {overview.range.to}</h2></div>
          <div className="card-body">
            <dl className="kv">
              <div><dt>GST inside your sales</dt><dd>{inr(outputGst, true)}</dd></div>
              <div><dt>GST paid on business bills</dt><dd>{inr(t.expenses_gst, true)}</dd></div>
              <div><dt>Estimated GST to pay</dt><dd>{s.gst_registered ? inr(Math.max(0, outputGst - inputGst), true) : "Nothing — not registered"}</dd></div>
              <div><dt>Store tax kept by Google</dt><dd>{inr(t.store_tax, true)}</dd></div>
            </dl>
            <p className="muted" style={{ marginTop: 14 }}>
              Your prices already include GST, so once registered, {s.gst_rate}/{100 + s.gst_rate} of each sale is tax
              (₹{(299 * s.gst_rate / (100 + s.gst_rate)).toFixed(2)} of a ₹299 plan). Your accountant files the returns;
              this page is an estimate for planning, not a tax return.
            </p>
          </div>
        </section>
      </div>

      <section className="card">
        <div className="card-head"><h2>Steps when you reach the limit</h2></div>
        <ol className="card-body steps">
          <li>At the early warning ({inr(g.warning)}): book a chartered accountant and keep your PAN, Aadhaar, bank details and address proof ready.</li>
          <li>Register for GST on the GST portal within 30 days of crossing {inr(g.threshold)} in a financial year.</li>
          <li>Add your GSTIN to Play Console (Payments profile) so Google&apos;s invoices to you carry it.</li>
          <li>Turn on “GST registered” below with the date it started. This page then works out the GST in every sale from that day.</li>
          <li>Each month, record costs with the GST on their invoices so the claimable GST (input tax credit) is ready for your accountant.</li>
          <li>Send the Export for CA spreadsheets every month or quarter.</li>
        </ol>
      </section>

      <section className="card">
        <div className="card-head"><h2>Money settings</h2><span className="muted">Last changed {formatDateTime(s.updated_at)}</span></div>
        <form action={updateFinanceSettings} className="card-body stack">
          <input type="hidden" name="returnTo" value={returnTo} />
          <div className="form-grid">
            <label className="field">GST registered
              <select name="gstRegistered" className="select" defaultValue={s.gst_registered ? "true" : "false"}>
                <option value="false">No</option>
                <option value="true">Yes</option>
              </select>
            </label>
            <label className="field">Registered from
              <input type="date" name="gstRegisteredFrom" className="input" defaultValue={s.gst_registered_from ?? ""} />
            </label>
            <label className="field">GSTIN
              <input name="gstin" className="input" maxLength={15} defaultValue={s.gstin ?? ""} placeholder="15 characters" />
            </label>
            <label className="field">GST rate (%)
              <input type="number" name="gstRate" className="input" min="0" max="40" step="0.01" defaultValue={s.gst_rate} />
            </label>
            <label className="field">Registration limit (₹ a year)
              <input type="number" name="gstThreshold" className="input" min="1" step="1" defaultValue={s.gst_threshold_inr} />
            </label>
            <label className="field">Early warning at (₹)
              <input type="number" name="gstWarning" className="input" min="1" step="1" defaultValue={s.gst_warning_inr} />
            </label>
            <label className="field">Google&apos;s fee when not reported (%)
              <input type="number" name="storeFeePercent" className="input" min="0" max="50" step="0.01" defaultValue={s.store_fee_percent} />
            </label>
            <label className="field">Financial year starts in
              <select name="fyStartMonth" className="select" defaultValue={String(s.fy_start_month)}>
                {monthNames.map((name, index) => <option key={name} value={index + 1}>{name}</option>)}
              </select>
            </label>
            <label className="field span-all">Reason for the change (kept in the audit trail)
              <input name="reason" className="input" required minLength={5} maxLength={500} placeholder="e.g. GST registration approved" />
            </label>
          </div>
          <div className="notice info"><Info size={18} aria-hidden="true" /><span>The limit is ₹20 lakh for services in most states and ₹10 lakh in some north-eastern states. Confirm yours with your accountant.</span></div>
          <div className="form-actions"><SubmitButton className="btn btn-primary">Save settings</SubmitButton></div>
        </form>
      </section>
    </div>
  );
}
