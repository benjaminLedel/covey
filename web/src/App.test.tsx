import type { ReactElement } from "react";
import { describe, it, expect, beforeEach, vi } from "vitest";
import { screen, render, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router";
import App from "./App";
import { api } from "./api";
import { merkeSprache } from "./i18n";
import { useGerman, testPrincipal } from "./test/render";

/* What happens when the session ends.

   Two paths lead there and both ended in nothing before: whoever reloaded the
   page landed on the 404 of the public website under their app address (which
   does not know /agents/…); whoever clicked on stayed in a shell that filled
   with error messages. Both should end at the
   login, carrying the way back. */

// App renders its own routes; the scaffold from test/render.tsx hangs them
// under a splat route and would shift the paths. So directly here.
function renderApp(ui: ReactElement, route: string) {
  const qc = new QueryClient({
    defaultOptions: { queries: { retry: false, gcTime: 0, staleTime: 0 } },
  });
  return render(
    <QueryClientProvider client={qc}>
      <MemoryRouter initialEntries={[route]}>{ui}</MemoryRouter>
    </QueryClientProvider>,
  );
}

/* A server that knows the session and then does not. Everything except
   /auth/me is beside the point, the shell asks for a number of things while it
   builds that carry nothing here. */
function serverMitSitzung(angemeldet: () => boolean, teamSurface = false, ssoOnly = false) {
  vi.stubGlobal(
    "fetch",
    vi.fn(async (input: RequestInfo | URL) => {
      const url = typeof input === "string" ? input : input.toString();
      const abgelehnt = new Response(JSON.stringify({ error: "session expired" }), { status: 401 });
      if (url.includes("/public/signup-state")) {
        return Response.json({ mode: "off", site_name: "covey", source: "", sso_only: ssoOnly });
      }
      if (!angemeldet()) return abgelehnt;
      if (url.includes("/auth/me")) {
        return new Response(JSON.stringify({ ...testPrincipal(), TeamSurface: teamSurface }), {
          status: 200,
          headers: { "Content-Type": "application/json" },
        });
      }
      // Two queries of the shell expect an object instead of a list: the setup
      // checklist and the build line in the footer.
      const leer = url.includes("/onboarding")
        ? { steps: [], done: true }
        : url.includes("/version")
          ? { version: "test", commit: "0000000", go: "", built_at: "", dirty: false }
          : [];
      return new Response(JSON.stringify(leer), {
        status: 200,
        headers: { "Content-Type": "application/json" },
      });
    }),
  );
}

beforeEach(() => {
  useGerman();
  merkeSprache("de");
  // These tests are about the session, not about the first sign-in: the
  // person here has long chosen how much they want to see (#864).
  localStorage.setItem("covey.level", "standard");
  // The shell opens an event stream; jsdom does not know EventSource.
  vi.stubGlobal(
    "EventSource",
    class {
      close() {}
      addEventListener() {}
    },
  );
  /* The public website brings its own background (canvas, scroll reveals).
     jsdom has neither; without stand-ins the login page dies on its
     decoration before the test sees it. */
  vi.stubGlobal(
    "IntersectionObserver",
    class {
      observe() {}
      unobserve() {}
      disconnect() {}
    },
  );
  vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockReturnValue(null);
  vi.stubGlobal("matchMedia", () => ({
    matches: false,
    addEventListener() {},
    removeEventListener() {},
  }));
});

describe("App ohne gültige Sitzung", () => {
  it.each(["/", "/reset", "/verify", "/registrieren"])("nur Firmenlogin auf %s", async (path) => {
    serverMitSitzung(() => false, false, true);
    renderApp(<App />, path + "?sso_error=provider");
    expect(await screen.findByRole("link", { name: "Mit Firmenkonto anmelden" })).toHaveAttribute(
      "href", "/api/sso/start",
    );
    expect(screen.getByRole("alert")).toHaveTextContent(/Anmeldedienst/);
    expect(document.querySelector("input")).toBeNull();
  });

  it("leitet von einer Adresse der Oberfläche auf die Anmeldung um", async () => {
    serverMitSitzung(() => false);
    renderApp(<App />, "/agents/1234");

    // Not the 404 of the public website, but the login form …
    expect(await screen.findByLabelText("Passwort")).toBeInTheDocument();
    // … and a sentence why one stands here again (the ?weiter= parameter from
    // the redirect carries it).
    expect(screen.getByText(/Sitzung ist abgelaufen/)).toBeInTheDocument();
  });

  it("lässt die Adressen aus einer Mail durch, statt sie zur Anmeldung zu schicken", async () => {
    /* The case /reset and /verify were built for was the one case where they
       did not work: someone who forgot their password is not signed in. The
       redirect reached before them and sent them to /anmelden?weiter=%2Freset,
       which is where they cannot get further, with the notice that their
       session had expired. The same path hit the confirmation link from the
       signup mail (#210). */
    serverMitSitzung(() => false);
    renderApp(<App />, "/reset");

    expect(await screen.findByText("Passwort zurücksetzen")).toBeInTheDocument();
    expect(screen.getByLabelText("E-Mail-Adresse")).toBeInTheDocument();
    expect(screen.queryByText(/Sitzung ist abgelaufen/)).not.toBeInTheDocument();
  });

  it("zeigt auf der Wurzel die Anmeldung, ohne von einer Sitzung zu reden", async () => {
    serverMitSitzung(() => false);
    renderApp(<App />, "/");

    /* Since the website moved out (#130), "/" here is the login and nothing
       else. Whoever was never signed in should therefore not read that their
       session expired. */
    expect(await screen.findByLabelText("Passwort")).toBeInTheDocument();
    expect(screen.queryByText(/Sitzung ist abgelaufen/)).not.toBeInTheDocument();
  });

  it("zeigt den Fehler einer gescheiterten Single-Sign-on-Anmeldung auf der Wurzel (#736)", async () => {
    /* The callback answers 303 to /?sso_error=<code>; the redirect to the
       sign-in path used to drop the query and with it the reason. */
    serverMitSitzung(() => false);
    renderApp(<App />, "/?sso_error=token");

    expect(await screen.findByRole("alert")).toHaveTextContent(/Client-Secret und Weiterleitungsadresse/);
    expect(screen.queryByText(/Sitzung ist abgelaufen/)).not.toBeInTheDocument();
  });
});

describe("App bei ablaufender Sitzung", () => {
  it("schaltet auf die Anmeldung um, sobald der Server mit 401 antwortet", async () => {
    let angemeldet = true;
    serverMitSitzung(() => angemeldet);
    renderApp(<App />, "/inbox");

    // Signed in: the shell stands (the navigation is its most visible part).
    expect(await screen.findByText("Agenten")).toBeInTheDocument();

    // The session ends on the server side; the next request of the UI brings
    // it to light.
    angemeldet = false;
    await api("/agents").catch(() => {});

    await waitFor(() => expect(screen.getByLabelText("Passwort")).toBeInTheDocument());
    expect(screen.queryByText("Agenten")).not.toBeInTheDocument();
  });

  it("landet auch von der Übersicht aus auf der Anmeldung", async () => {
    /* Whoever loses the session on the dashboard should see the login and read
       why they stand in front of it again, also from the agent list, where a
       first visitor does not get the sentence just now. The list moved from
       "/" to "/agents" when the workspace took the root. */
    let angemeldet = true;
    serverMitSitzung(() => angemeldet);
    renderApp(<App />, "/agents");

    // On the dashboard `Agenten` stands twice: in the navigation and as a
    // heading.
    expect((await screen.findAllByText("Agenten")).length).toBeGreaterThan(0);

    angemeldet = false;
    await api("/agents").catch(() => {});

    await waitFor(() => expect(screen.getByLabelText("Passwort")).toBeInTheDocument());
    expect(screen.getByText(/Sitzung ist abgelaufen/)).toBeInTheDocument();
  });
});

/* The team surface is an opt-in per organisation (#328). Which shell the root
   gets is read from /auth/me, and off must mean the console at the root and no
   switch to a surface that is not there. */
describe("App und die Team-Oberfläche", () => {
  it("gibt die Wurzel der Verwaltung, solange die Organisation das Team nicht eingeschaltet hat", async () => {
    serverMitSitzung(() => true, false);
    renderApp(<App />, "/");

    expect((await screen.findAllByText("Agenten")).length).toBeGreaterThan(0);
    // The rail has no team to go to (#389).
    expect(screen.getByRole("navigation", { name: "Bereiche" })).toBeInTheDocument();
    expect(screen.queryByRole("link", { name: "Team" })).not.toBeInTheDocument();
  });

  it("gibt die Wurzel dem Team, wenn die Organisation es eingeschaltet hat", async () => {
    // The page measures itself; jsdom does not.
    vi.stubGlobal(
      "ResizeObserver",
      class {
        observe() {}
        unobserve() {}
        disconnect() {}
      },
    );
    serverMitSitzung(() => true, true);
    renderApp(<App />, "/");

    // The root is the team's place, and the sidebar names it so (#864).
    expect((await screen.findByRole("link", { name: "Team" })).getAttribute("href")).toBe("/");
    // Administration is a row among the places (#387).
    // The agent list is a view of the team here, so the console opens on its
    // first page of its own, as the apps do (#926).
    expect(screen.getByRole("link", { name: "Verwaltung" }).getAttribute("href")).toBe("/guardrails");
  });
});

/* The pairing link lands here when no app took it (#333): the same page
   signed in or not — the code is the badge, the login has nothing to add. */
describe("App und der Kopplungslink", () => {
  for (const angemeldet of [false, true]) {
    it(`reicht /pair an die App weiter (${angemeldet ? "angemeldet" : "abgemeldet"})`, async () => {
      serverMitSitzung(() => angemeldet);
      renderApp(<App />, "/pair?code=coveypair_abc");

      const link = await screen.findByRole("link", { name: "In der App öffnen" });
      expect(link.getAttribute("href")).toBe(
        `covey://pair?instance=${encodeURIComponent(window.location.origin)}&code=coveypair_abc`,
      );
      expect(screen.queryByLabelText("Passwort")).not.toBeInTheDocument();
    });
  }
});

/* At phone width the console's navigation is a drawer behind a button in a
   bar above the page (#463): the button says whether it is open, Escape and
   the scrim close it, a link closes it, and focus comes back to the button. */
describe("App bei Telefonbreite", () => {
  beforeEach(() => {
    vi.stubGlobal("matchMedia", (q: string) => ({
      matches: q.includes("max-width"),
      addEventListener() {},
      removeEventListener() {},
    }));
  });

  it("legt die Navigation der Verwaltung hinter einen Knopf", async () => {
    serverMitSitzung(() => true);
    // The inbox reads an object, not a list; everything else may stay empty.
    const server = globalThis.fetch;
    vi.stubGlobal("fetch", (input: RequestInfo | URL, init?: RequestInit) =>
      String(input).includes("/inbox")
        ? Promise.resolve(new Response(JSON.stringify({ items: [], pending: 0 }), { status: 200, headers: { "Content-Type": "application/json" } }))
        : server(input, init),
    );
    const { container } = renderApp(<App />, "/inbox");

    const knopf = await screen.findByRole("button", { name: "Menü" });
    const leiste = container.querySelector("#konsole-nav")!;
    expect(knopf).toHaveAttribute("aria-expanded", "false");
    expect(knopf).toHaveAttribute("aria-controls", "konsole-nav");
    expect(leiste).toHaveAttribute("inert");
    // The bar names the page the hidden navigation would otherwise mark.
    expect(container.querySelector(".konsole-bar-titel")).toHaveTextContent("Posteingang");

    // Open: a dialog, focus inside it, on the page one is on.
    knopf.click();
    await waitFor(() => expect(knopf).toHaveAttribute("aria-expanded", "true"));
    expect(leiste).not.toHaveAttribute("inert");
    expect(leiste).toHaveAttribute("role", "dialog");
    expect(leiste).toHaveAttribute("aria-modal", "true");
    expect(leiste.contains(document.activeElement)).toBe(true);
    expect(document.activeElement).toHaveTextContent("Posteingang");

    // Escape closes it and gives focus back to the button.
    document.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
    await waitFor(() => expect(knopf).toHaveAttribute("aria-expanded", "false"));
    expect(document.activeElement).toBe(knopf);

    // The scrim closes it.
    knopf.click();
    await waitFor(() => expect(knopf).toHaveAttribute("aria-expanded", "true"));
    (container.querySelector(".konsole-scrim") as HTMLElement).click();
    await waitFor(() => expect(knopf).toHaveAttribute("aria-expanded", "false"));

    // A link navigates and closes it.
    knopf.click();
    await waitFor(() => expect(knopf).toHaveAttribute("aria-expanded", "true"));
    const agenten = [...leiste.querySelectorAll("a")].find((a) => a.textContent === "Agenten")!;
    agenten.click();
    await waitFor(() => expect(knopf).toHaveAttribute("aria-expanded", "false"));
    await waitFor(() => expect(container.querySelector(".konsole-bar-titel")).toHaveTextContent("Agenten"));
  });
});
