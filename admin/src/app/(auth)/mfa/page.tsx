import { redirect } from "next/navigation";
import { requireStaffSession } from "@/lib/auth";
import { MfaEnrollment } from "@/components/mfa-enrollment";
import { getPendingMfaFactor, getVerifiedMfaFactors } from "./actions";

export const metadata = { title: "Security check" };

type MfaPageProps = {
  searchParams: Promise<{ error?: string; replace?: string }>;
};

export default async function MfaPage({ searchParams }: MfaPageProps) {
  const admin = await requireStaffSession();
  const params = await searchParams;
  const pendingFactor = await getPendingMfaFactor(admin.id);
  const verified = admin.aal === "aal2" && admin.hasVerifiedTotp;
  if (verified && !pendingFactor && !params.error && params.replace !== "1") redirect("/dashboard");
  // Skip the factor lookup when the context already says none is verified.
  const factors = admin.hasVerifiedTotp ? await getVerifiedMfaFactors() : [];
  return (
    <main className="auth">
      <MfaEnrollment
        initialFactorId={factors[0]?.id}
        factors={factors}
        verifiedSession={verified}
        hasAuthenticator={admin.hasVerifiedTotp}
        pendingFactor={pendingFactor}
        error={params.error}
      />
    </main>
  );
}
