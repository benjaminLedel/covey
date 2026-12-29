import { useState } from "react";
import { Link } from "react-router";
import { useTranslation } from "react-i18next";
import { ApiError } from "../api";
import { Blatt } from "./chrome";
import { usePublicLang } from "./lang";
import { pathOf } from "./routes";
import ProviderButtons from "./ProviderButtons";
import { signup, useSignupState } from "./signupState";

/* Sign up (/registrieren, /en/sign-up) — the way into the product for all
   who have no installation.

   The waitlist code is the first gate, so it stands at the top and not at
   the bottom: without it the form is pointless, and whoever has none should
   read that before thinking up a password (FR-002).

   An organisation is NOT chosen here. The account comes first, the
   membership after — joining or founding one yourself is decided after the
   e-mail is confirmed, in the signed-in state. */

const MIN_PASSWORT = 8;

export default function SignUp() {
  const { t } = useTranslation();
  const lang = usePublicLang();
  const { state, loading } = useSignupState();

  const [code, setCode] = useState("");
  const [name, setName] = useState("");
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  /* null = not submitted yet; otherwise: whether a confirmation is on its way. */
  const [fertig, setFertig] = useState<boolean | null>(null);

  const absenden = async (e: React.FormEvent) => {
    e.preventDefault();
    setBusy(true);
    setError("");
    try {
      const res = await signup({
        code: code.trim(),
        email: email.trim(),
        display_name: name.trim(),
        password,
        lang,
      });
      setFertig(res.verification_sent);
    } catch (err) {
      /* The error message of the server is the more exact one: it tells the
         used-up code apart from the unknown one and the taken address from the
         invalid one. Only when none comes does this hold its own sentence. */
      setError(err instanceof ApiError && err.message ? err.message : t("public.signup.error"));
    } finally {
      setBusy(false);
    }
  };

  const rahmen = (inhalt: React.ReactNode) => (
    <Blatt>
      <p className="pub-tagline">{t("public.signup.subtitle")}</p>
      {inhalt}
    </Blatt>
  );

  /* While the answer is outstanding this holds nothing. A form that can
     vanish again right away is worse than one moment of quiet. */
  if (loading) return rahmen(null);

  if (state.mode === "off") {
    return rahmen(
      <div className="pub-form">
        <h2 className="pub-title">{t("public.signup.closed.title")}</h2>
        <p className="pub-lead">{t("public.signup.closed.text")}</p>
        <Link
          className="btn pub-go"
          to={pathOf("anmelden", lang)}
        >
          {t("public.signup.signIn")}
        </Link>
      </div>,
    );
  }

  if (fertig !== null) {
    /* Two endings, because two different things happened. Whoever gets no
       mail must not be left waiting for one. */
    const zweig = fertig ? "done" : "created";
    return rahmen(
      <div className="pub-form">
        <h2 className="pub-title">{t(`public.signup.${zweig}.title`)}</h2>
        <p className="pub-lead">
          {t(`public.signup.${zweig}.text`, { email: email.trim() })}
        </p>
      </div>,
    );
  }

  const codeNoetig = state.mode === "waitlist";

  /* The form is the first step of the onboarding (#864), so it opens with
     the onboarding's question and one sentence about what follows, not with
     the name of the page. */
  return (
    <Blatt>
      <h1 className="pub-gross">{t("onboarding.signup.title")}</h1>
      <p className="pub-tagline">{t("onboarding.signup.lead")}</p>
      <form onSubmit={absenden} className="pub-form">
        {codeNoetig && (
          <>
            <label htmlFor="code">{t("public.signup.code")}</label>
            <input
              id="code"
              value={code}
              onChange={(e) => setCode(e.target.value)}
              autoComplete="off"
              autoCapitalize="characters"
              spellCheck={false}
              required
            />
            <p className="pub-hint">{t("public.signup.codeHint")}</p>
          </>
        )}

        <label htmlFor="name">{t("public.signup.name")}</label>
        <input
          id="name"
          value={name}
          onChange={(e) => setName(e.target.value)}
          autoComplete="name"
          required
        />

        <label htmlFor="email">{t("public.signup.email")}</label>
        <input
          id="email"
          type="email"
          value={email}
          onChange={(e) => setEmail(e.target.value)}
          autoComplete="username"
          required
        />

        <label htmlFor="password">{t("public.signup.password")}</label>
        <input
          id="password"
          type="password"
          value={password}
          onChange={(e) => setPassword(e.target.value)}
          autoComplete="new-password"
          minLength={MIN_PASSWORT}
          required
        />
        <p className="pub-hint">{t("public.signup.passwordHint", { min: MIN_PASSWORT })}</p>

        {error && <p className="pub-error">{error}</p>}

        <button className="btn primary pub-go" disabled={busy}>
          {busy ? t("public.signup.submitting") : t("public.signup.submit")}
        </button>

        {/* With a waitlist a provider cannot create the account: there is no
            field for the code on the way. */}
        {!codeNoetig && <ProviderButtons offered={state.signin} lang={lang} />}

        <p className="pub-alt">
          {t("public.signup.haveAccount")}{" "}
          <Link to={pathOf("anmelden", lang)}>{t("public.signup.signIn")}</Link>
        </p>
      </form>
    </Blatt>
  );
}
