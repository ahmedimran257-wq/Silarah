import { QRCodeSVG } from "qrcode.react";
import { signOut } from "@/app/(auth)/login/actions";
import {
  enrollAuthenticatorForm,
  type PendingMfaFactor,
  replaceAuthenticatorForm,
  verifyAuthenticatorForm,
} from "@/app/(auth)/mfa/actions";

type MfaEnrollmentProps = {
  factors?: { id: string; name: string }[];
  verifiedSession?: boolean;
  hasAuthenticator?: boolean;
  initialFactorId?: string;
  pendingFactor?: PendingMfaFactor;
  error?: string;
};

const errorMessages: Record<string, string> = {
  setup: "Authenticator setup could not be started. Please try again.",
  replace: "The authenticator could not be replaced. Verify your current authenticator first, then try again.",
  verify: "The code was not accepted. Enter a fresh code and try again.",
};

export function MfaEnrollment({ initialFactorId, factors = [], pendingFactor, error, verifiedSession, hasAuthenticator }: MfaEnrollmentProps) {
  const factorId = pendingFactor?.factorId ?? initialFactorId;
  const errorMessage = error ? errorMessages[error] : undefined;
  const replacing = verifiedSession && initialFactorId && !pendingFactor;
  const chooseFactor = factors.length > 1 && !pendingFactor ? (
    <label className="field">Authenticator entry
      <select className="input" name="factorId" defaultValue={initialFactorId}>
        {factors.map((f, i) => <option key={f.id} value={f.id}>{i + 1}. {f.name}</option>)}
      </select>
    </label>
  ) : <input type="hidden" name="factorId" value={factorId} />;

  return (
    <section className="auth-card" aria-labelledby="mfa-title">
      <div className="brand">
        <span className="brand-mark" aria-hidden="true">S</span>
        <span><strong>Silarah</strong><small>Security check</small></span>
      </div>
      <h1 id="mfa-title">{replacing ? "Manage authenticators" : factorId ? "Enter your code" : "Protect this account"}</h1>
      <p className="lede">
        Silarah staff accounts need a six-digit code from an authenticator app.
      </p>

      {replacing ? (
        <form action={replaceAuthenticatorForm} className="auth-form">
          {chooseFactor}
          {factors.length === 1 ? (
            <>
              <p className="muted">Add a backup on a second device. You can use either entry at sign-in.</p>
              <button type="submit" name="mode" value="backup" className="btn btn-primary">Add backup authenticator</button>
            </>
          ) : null}
          <p className="muted">Keep your current entry until the new one is verified. Scan the new QR code and enter a code from that entry.</p>
          {errorMessage ? <p className="notice danger" role="alert">{errorMessage}</p> : null}
          <button type="submit" name="mode" value="replace" className="btn">Start replacement</button>
          <a href="/dashboard" className="text-button">Cancel</a>
        </form>
      ) : !factorId && hasAuthenticator ? (
        <p className="notice danger" role="alert">We could not load your authenticator. <a href="/mfa">Try again</a></p>
      ) : !factorId ? (
        <form action={enrollAuthenticatorForm} className="auth-form">
          <p className="muted">
            Set up an authenticator app such as Google Authenticator or 1Password before entering the console.
          </p>
          <button type="submit" className="btn btn-primary">Set up authenticator</button>
        </form>
      ) : (
        <form action={verifyAuthenticatorForm} className="auth-form">
          {chooseFactor}
          {pendingFactor ? (
            <div className="qr">
              <QRCodeSVG value={pendingFactor.uri} size={176} includeMargin />
              <p className="muted">
                Scan this code with your authenticator app, then enter its current six-digit code below.
              </p>
            </div>
          ) : null}
          <label className="field" htmlFor="totp">Six-digit code
            <input
              id="totp"
              name="code"
              className="input otp"
              inputMode="numeric"
              autoComplete="one-time-code"
              pattern="[0-9]{6}"
              maxLength={6}
              autoFocus
              placeholder="000000"
              required
            />
          </label>
          {errorMessage ? <p className="notice danger" role="alert"><span>{errorMessage}</span></p> : null}
          <button type="submit" className="btn btn-primary">Verify and continue</button>
        </form>
      )}

      {!factorId && errorMessage ? <p className="notice danger" role="alert"><span>{errorMessage}</span></p> : null}

      <div className="auth-foot">
        <div className="stack">
          {factorId && !pendingFactor && !verifiedSession ? (
            <details className="disclosure">
              <summary className="text-button">Lost your authenticator?</summary>
              <p className="muted">Restore your authenticator backup first. In Google Authenticator, sign in with the same Google account if you synced your codes.</p>
              <p className="muted">If you still have a verified session, open Replace authenticator there. Otherwise ask another super administrator to reset it in Staff access. A sole owner needs account recovery through the Supabase project owner. Resetting your password alone will not restore your codes.</p>
            </details>
          ) : null}
          <form action={signOut}>
            <button type="submit" className="text-button">Use another staff account</button>
          </form>
        </div>
      </div>
    </section>
  );
}
