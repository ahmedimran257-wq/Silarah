import { importPKCS8, SignJWT } from "jose";

export async function playToken(encoded: string) {
  const account = JSON.parse(atob(encoded));
  const url = "https://oauth2.googleapis.com/token";
  if (
    account.type !== "service_account" || account.token_uri !== url ||
    !account.client_email?.endsWith(".iam.gserviceaccount.com")
  ) throw Error("reader configuration");
  const key = await importPKCS8(account.private_key, "RS256");
  const assertion = await new SignJWT({
    scope: "https://www.googleapis.com/auth/androidpublisher",
  })
    .setProtectedHeader({ alg: "RS256", typ: "JWT" }).setIssuer(
      account.client_email,
    )
    .setAudience(url).setIssuedAt().setExpirationTime("5m").sign(key);
  const response = await fetch(url, {
    method: "POST",
    redirect: "error",
    signal: AbortSignal.timeout(7000),
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
  });
  if (!response.ok) throw Error("reader unavailable");
  const { access_token } = await response.json();
  if (!access_token) throw Error("reader unavailable");
  return access_token as string;
}
