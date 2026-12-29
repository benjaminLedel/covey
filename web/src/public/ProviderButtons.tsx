import { useTranslation } from "react-i18next";

export const PROVIDER: Record<string, string> = { apple: "Apple", google: "Google" };

/* The providers' own marks: Apple's in the colour of the text, Google's in its
   four, as both ask for on a button of this kind. */
export function Mark({ provider }: { provider: string }) {
  if (provider === "apple")
    return (
      <svg width="18" height="18" viewBox="0 0 24 24" fill="currentColor" aria-hidden>
        <path d="M17.05 12.54c-.03-2.85 2.33-4.22 2.43-4.29-1.33-1.94-3.39-2.2-4.12-2.23-1.75-.18-3.42 1.03-4.31 1.03-.89 0-2.26-1.01-3.72-.98-1.91.03-3.68 1.11-4.66 2.82-1.99 3.45-.51 8.56 1.43 11.36.95 1.37 2.08 2.91 3.56 2.86 1.43-.06 1.97-.93 3.7-.93 1.72 0 2.21.93 3.72.9 1.54-.03 2.51-1.4 3.45-2.78 1.09-1.59 1.54-3.13 1.56-3.21-.03-.01-2.99-1.15-3.04-4.55zM14.2 4.17c.79-.96 1.32-2.28 1.18-3.6-1.13.05-2.51.76-3.32 1.71-.73.84-1.37 2.2-1.2 3.49 1.27.1 2.56-.64 3.34-1.6z" />
      </svg>
    );
  return (
    <svg width="18" height="18" viewBox="0 0 18 18" aria-hidden>
      <path fill="#4285F4" d="M17.64 9.2c0-.64-.06-1.25-.16-1.84H9v3.48h4.84a4.14 4.14 0 0 1-1.8 2.72v2.26h2.92c1.7-1.57 2.68-3.88 2.68-6.62z" />
      <path fill="#34A853" d="M9 18c2.43 0 4.47-.8 5.96-2.18l-2.92-2.26c-.8.54-1.84.86-3.04.86-2.34 0-4.33-1.58-5.04-3.71H.96v2.33A9 9 0 0 0 9 18z" />
      <path fill="#FBBC05" d="M3.96 10.71A5.41 5.41 0 0 1 3.68 9c0-.6.1-1.17.28-1.71V4.96H.96A9 9 0 0 0 0 9c0 1.45.35 2.83.96 4.04l3-2.33z" />
      <path fill="#EA4335" d="M9 3.58c1.32 0 2.5.45 3.44 1.35l2.58-2.59A9 9 0 0 0 .96 4.96l3 2.33C4.67 5.16 6.66 3.58 9 3.58z" />
    </svg>
  );
}

/** The public providers of this installation (#1017), on the sign-in card and
 *  the registration. Links, not requests: the sign-in is a navigation. */
export default function ProviderButtons({ offered, lang }: { offered?: string[]; lang: string }) {
  const { t } = useTranslation();
  const known = (offered ?? []).filter((p) => PROVIDER[p]);
  if (known.length === 0) return null;
  return (
    <>
      <div className="pub-divider" aria-hidden>
        <span />
        {t("signin.or")}
        <span />
      </div>
      <div className="pub-providers">
        {known.map((p) => (
          <a key={p} className="btn pub-go" href={`/api/signin/${p}/start?lang=${lang}`}>
            <Mark provider={p} />
            {t("signin.with", { provider: PROVIDER[p] })}
          </a>
        ))}
      </div>
    </>
  );
}
