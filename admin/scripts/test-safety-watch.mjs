import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";
import ts from "typescript";
import * as jsxRuntime from "react/jsx-runtime";
import { renderToStaticMarkup } from "react-dom/server";

// Render the real asynchronous component with fixture data only. No Supabase
// login, member evidence or service-role credentials are needed for this test.
const file = new URL("../src/app/(staff)/moderation/page.tsx", import.meta.url);
const { outputText } = ts.transpileModule(
  readFileSync(file, "utf8") + "\nexport { SafetyWatch };",
  { compilerOptions: { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS, jsx: ts.JsxEmit.ReactJSX } },
);
let response;
const exports = {};
const dependencies = {
  "react/jsx-runtime": jsxRuntime,
  "@/lib/operations": { getSafetyClock: async () => {
    if (!response) throw Error("private database diagnostics");
    return response;
  } },
  "@/components/ui": { formatDateTime: value => value },
  "next/link": { default: ({ href, children }) => jsxRuntime.jsx("a", { href, children }) },
  "../actions": { updateSafetyClock: async () => {} },
};
vm.runInNewContext(outputText, { exports, crypto, require: key => dependencies[key] ?? {} });
async function render() {
  return renderToStaticMarkup(await exports.SafetyWatch({ returnTo: "/moderation?tab=reports" }));
}
const unavailable = await render();
assert.match(unavailable, /monitoring unavailable/);
assert.doesNotMatch(unavailable, /private database diagnostics|Acknowledge/);
const now = "2026-12-16T12:00:00Z";
response = { healthy: false, last_ok: null, held: true, failed_mail: 1, cases: [], open_count: 0 };
const stale = await render();
assert.match(stale, /Check the timer/);
assert.match(stale, /staff email is on hold/);
assert.match(stale, /mail is delayed/);
assert.match(stale, /First received in India/);
assert.doesNotMatch(stale, /Close mailbox case/);
const ref = crypto.randomUUID();
const item = { kind: "profile", ref, received_at: now, due_at: now, acknowledged_at: null };
response = { ...response, healthy: true, last_ok: now, cases: [item], open_count: 1 };
const pending = await render();
assert.ok(pending.includes("/moderation?tab=reports#case-" + ref));
assert.match(pending, /Needs acknowledgement/);
assert.match(pending, />Acknowledge</);
assert.doesNotMatch(pending, /Close mailbox case/);
item.acknowledged_at = now;
item.kind = "message";
const message = await render();
assert.ok(message.includes("/moderation?tab=messages#case-" + ref));
assert.doesNotMatch(message, />Acknowledge<|Close mailbox case/);
item.kind = "email";
const email = await render();
assert.match(email, /Close mailbox case/);
assert.match(email, /I verified access/);
assert.doesNotMatch(email, /Review report/);
item.acknowledged_at = null;
assert.doesNotMatch(await render(), /Close mailbox case/);
console.log("PASS: unavailable and stale monitoring, delayed mail, queue links, unacknowledged and acknowledged cases, email safeguards.");
