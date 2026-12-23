"use server";

import { cookies } from "next/headers";
import { createHmac, randomUUID, timingSafeEqual } from "node:crypto";
import { redirect } from "next/navigation";
import { z } from "zod";
import { requireStaffSession } from "@/lib/auth";
import { createAdminClient } from "@/lib/supabase/admin";
import { createClient } from "@/lib/supabase/server";

const requestTimeoutMs = 10000;
const pendingMfaCookieName = "silarah_admin_pending_mfa";

export type PendingMfaFactor = {
  factorId: string;
  uri: string;
  previousFactorId?: string;
};

const pendingCookieSecret =
  process.env.ADMIN_MFA_COOKIE_SECRET ?? process.env.SUPABASE_SERVICE_ROLE_KEY;

function encodePendingFactor(value: Record<string, string>) {
  if (!pendingCookieSecret) throw new Error("MFA cookie secret is not configured.");
  const payload = Buffer.from(JSON.stringify(value)).toString("base64url");
  const signature = createHmac("sha256", pendingCookieSecret)
    .update(payload)
    .digest("base64url");
  return `${payload}.${signature}`;
}

function decodePendingFactor(raw: string): unknown {
  if (!pendingCookieSecret) return undefined;
  const [payload, signature] = raw.split(".");
  if (!payload || !signature) return undefined;
  const expected = createHmac("sha256", pendingCookieSecret)
    .update(payload)
    .digest("base64url");
  const actualBuffer = Buffer.from(signature);
  const expectedBuffer = Buffer.from(expected);
  if (
    actualBuffer.length !== expectedBuffer.length ||
    !timingSafeEqual(actualBuffer, expectedBuffer)
  ) return undefined;
  return JSON.parse(Buffer.from(payload, "base64url").toString("utf8"));
}

async function withTimeout<T>(request: PromiseLike<T>): Promise<T> {
  let timeoutId: ReturnType<typeof setTimeout> | undefined;

  try {
    return await Promise.race([
      request,
      new Promise<T>((_, reject) => {
        timeoutId = setTimeout(
          () => reject(new Error("Security request timed out.")),
          requestTimeoutMs,
        );
      }),
    ]);
  } finally {
    if (timeoutId !== undefined) clearTimeout(timeoutId);
  }
}

async function getAuthenticatedClient() {
  const user = await withTimeout(requireStaffSession());
  const supabase = await createClient();
  return { supabase, user } as const;
}

async function setPendingMfaFactor(userId: string, factor: PendingMfaFactor) {
  const cookieStore = await cookies();
  cookieStore.set(
    pendingMfaCookieName,
    encodePendingFactor({
      userId,
      factorId: factor.factorId,
      uri: factor.uri,
      ...(factor.previousFactorId
        ? { previousFactorId: factor.previousFactorId }
        : {}),
    }),
    {
    httpOnly: true,
    maxAge: 10 * 60,
    path: "/mfa",
    sameSite: "strict",
    secure: process.env.NODE_ENV === "production",
    },
  );
}

async function clearPendingMfaFactor() {
  const cookieStore = await cookies();
  cookieStore.delete({ name: pendingMfaCookieName, path: "/mfa" });
}

export async function getPendingMfaFactor(userId: string): Promise<PendingMfaFactor | undefined> {
  const cookieStore = await cookies();
  const raw = cookieStore.get(pendingMfaCookieName)?.value;
  if (!raw) return undefined;

  try {
    const parsed = z
      .object({
        userId: z.string().uuid(),
        factorId: z.string().uuid(),
        uri: z.string().url(),
        previousFactorId: z.string().uuid().optional(),
      })
      .parse(decodePendingFactor(raw));
    if (parsed.userId !== userId) return undefined;
    return {
      factorId: parsed.factorId,
      uri: parsed.uri,
      previousFactorId: parsed.previousFactorId,
    };
  } catch {
    return undefined;
  }
}

export async function getVerifiedMfaFactors() {
  try {
    const session = await getAuthenticatedClient();

    const { data, error } = await withTimeout(session.supabase.auth.mfa.listFactors());
    if (error) return [];
    return (data?.totp ?? []).filter((factor) => factor.status === "verified")
      .map((factor) => ({ id: factor.id, name: factor.friendly_name || "Silarah Admin" }));
  } catch {
    return [];
  }
}

export async function getVerifiedMfaFactorId() {
  return (await getVerifiedMfaFactors())[0]?.id;
}

async function enrollAuthenticator() {
  try {
    const session = await getAuthenticatedClient();
    if (session.user.hasVerifiedTotp) return { ok: false as const };

    const { data, error } = await withTimeout(
      session.supabase.auth.mfa.enroll({
        factorType: "totp",
        friendlyName: `Silarah Admin ${randomUUID().slice(0, 8)}`,
      }),
    );
    if (error || !data) {
      return { ok: false as const, message: "Authenticator setup could not be started. Please try again." };
    }

    return {
      ok: true as const,
      userId: session.user.id,
      factorId: data.id,
      uri: data.totp.uri,
    };
  } catch {
    return { ok: false as const, message: "The security service did not respond. Please try again." };
  }
}

const replacementSchema = z.object({
  factorId: z.string().uuid(),
});

async function replaceAuthenticator(input: { factorId: string }, backup = false) {
  const parsed = replacementSchema.safeParse(input);
  if (!parsed.success) {
    return { ok: false as const, message: "Select your current authenticator and try again." };
  }

  try {
    const session = await getAuthenticatedClient();

    const { data: assurance, error: assuranceError } = await withTimeout(
      session.supabase.auth.mfa.getAuthenticatorAssuranceLevel(),
    );
    if (assuranceError || assurance?.currentLevel !== "aal2") {
      return {
        ok: false as const,
        message:
          "Verify your current authenticator first. Password-only replacement is not permitted.",
      };
    }

    // Only replace the signed-in staff member's verified factor. Keep it
    // working until the new one has been verified in this session.
    const existing = await withTimeout(session.supabase.auth.mfa.listFactors());
    if (existing.error || (backup && existing.data?.totp.length !== 1) || !existing.data?.totp.some(
      (factor) => factor.id === parsed.data.factorId && factor.status === "verified",
    )) return { ok: false as const };

    const { data, error: enrollError } = await withTimeout(
      session.supabase.auth.mfa.enroll({
        factorType: "totp",
        friendlyName: `Silarah Admin ${randomUUID().slice(0, 8)}`,
      }),
    );
    if (enrollError || !data) {
      return { ok: false as const, message: "A new authenticator could not be started. Please try again." };
    }

    return {
      ok: true as const,
      userId: session.user.id,
      factorId: data.id,
      uri: data.totp.uri,
      previousFactorId: backup ? undefined : parsed.data.factorId,
    };
  } catch {
    return { ok: false as const, message: "The security service did not respond. Please try again." };
  }
}

const verificationSchema = z.object({
  factorId: z.string().uuid(),
  code: z.string().regex(/^\d{6}$/),
});

async function verifyAuthenticator(input: { factorId: string; code: string }) {
  const parsed = verificationSchema.safeParse(input);
  if (!parsed.success) return { ok: false as const, message: "Enter the current six-digit authenticator code." };

  try {
    const session = await getAuthenticatedClient();

    const { data: challenge, error: challengeError } = await withTimeout(
      session.supabase.auth.mfa.challenge({ factorId: parsed.data.factorId }),
    );
    if (challengeError || !challenge) {
      return { ok: false as const, message: "Could not verify your authenticator. Please try again." };
    }

    const { error } = await withTimeout(
      session.supabase.auth.mfa.verify({
        factorId: parsed.data.factorId,
        challengeId: challenge.id,
        code: parsed.data.code,
      }),
    );
    if (error) {
      return { ok: false as const, message: "That code was not accepted. Check your authenticator and try again." };
    }

    const { data: assurance, error: assuranceError } = await withTimeout(
      session.supabase.auth.mfa.getAuthenticatorAssuranceLevel(),
    );
    if (assuranceError || assurance?.currentLevel !== "aal2") {
      return { ok: false as const, message: "Your code was accepted, but the secure session was not ready. Please enter a fresh code." };
    }

    const pending = await getPendingMfaFactor(session.user.id);
    if (
      pending?.factorId === parsed.data.factorId &&
      pending.previousFactorId &&
      pending.previousFactorId !== parsed.data.factorId
    ) {
      const adminClient = createAdminClient();
      const { error: removeError } = await withTimeout(
        adminClient.auth.admin.mfa.deleteFactor({
          id: pending.previousFactorId,
          userId: session.user.id,
        }),
      );
      if (removeError) {
        return {
          ok: false as const,
          message:
            "The new authenticator is active, but the old factor could not be retired. Contact another super administrator.",
        };
      }
    }

    return { ok: true as const };
  } catch {
    return { ok: false as const, message: "The security service did not respond. Please enter a fresh code and try again." };
  }
}

function redirectWithError(code: string): never {
  redirect(`/mfa?error=${code}`);
}

export async function enrollAuthenticatorForm() {
  const result = await enrollAuthenticator();
  if (!result.ok) redirectWithError("setup");

  await setPendingMfaFactor(result.userId, {
    factorId: result.factorId,
    uri: result.uri,
  });
  redirect("/mfa");
}

export async function replaceAuthenticatorForm(formData: FormData) {
  const result = await replaceAuthenticator({
    factorId: String(formData.get("factorId") ?? ""),
  }, formData.get("mode") === "backup");
  if (!result.ok) redirectWithError("replace");

  await setPendingMfaFactor(result.userId, {
    factorId: result.factorId,
    uri: result.uri,
    previousFactorId: result.previousFactorId,
  });
  redirect("/mfa");
}

export async function verifyAuthenticatorForm(formData: FormData) {
  const result = await verifyAuthenticator({
    factorId: String(formData.get("factorId") ?? ""),
    code: String(formData.get("code") ?? "").replace(/\D/g, "").slice(0, 6),
  });
  if (!result.ok) redirectWithError("verify");

  await clearPendingMfaFactor();
  redirect("/dashboard");
}
