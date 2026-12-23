import { createClient } from "@supabase/supabase-js";
import { isAuthorizedCronRequest } from "../_shared/cron_auth.ts";
import { readPlayOrder, type Sale } from "./orders.ts";
import { playToken } from "../_shared/play_reader.ts";

export async function handler(req: Request) {
  if (req.method !== "POST" || !await isAuthorizedCronRequest(req)) {
    return new Response(null, { status: 403 });
  }
  const url = Deno.env.get("SUPABASE_URL")!;
  const env = Deno.env.get("REVENUECAT_EXPECTED_ENVIRONMENT");
  if (
    !env || !["SANDBOX", "PRODUCTION"].includes(env) ||
    (url.includes("ykmgkrveucslglxvcyss") && env !== "SANDBOX")
  ) return new Response(null, { status: 503 });
  const client = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data, error } = await client.rpc("claim_play_pass_checks", {
    p_environment: env,
  });
  if (error) return new Response(null, { status: 503 });
  const sales = (data ?? []) as Sale[];
  if (!sales.length) return Response.json({ checked: 0 });
  const token = await playToken(Deno.env.get("PLAY_ORDERS_READER_B64") ?? "")
    .catch(() => "");
  let failed = 0;
  for (let i = 0; i < sales.length; i += 5) {
    await Promise.all(
      sales.slice(i, i + 5).map(async (sale) => {
        const proof = token
          ? await readPlayOrder(sale, token)
          : { state: "unavailable" };
        const result = await client.rpc("finish_play_pass_check", {
          p_sale: sale.sale_id,
          p_lease: sale.lease,
          p_evidence: { ...proof, environment: env },
        });
        if (
          result.error ||
          ["denied", "unavailable", "mismatch"].includes(result.data)
        ) failed++;
      }),
    );
  }
  return Response.json({ checked: sales.length, failed }, {
    status: failed ? 503 : 200,
  });
}

if (import.meta.main) Deno.serve(handler);
