import { describe, it, expect, beforeEach, vi } from "vitest";
import { screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import Setup from "./Setup";
import { mockFetch, renderWithProviders, testPrincipal, useGerman } from "../test/render";

/* The onboarding (spec/20): one question per page, the product's own steps
   and calls behind them. */

const FRESH = {
  engine_done: false,
  org_done: false,
  people_done: false,
  engines: [
    {
      name: "claude-code",
      label: "Claude Code",
      description: "Anthropic",
      credentials: [
        { kind: "api_key", label: "API-Schlüssel", secret: "anthropic_api_key" },
        { kind: "subscription", label: "Abo-Token", secret: "claude_code_oauth_token" },
      ],
      capabilities: { resume: true },
      setup: [],
    },
    // An engine without a credential declaration has nothing to ask for.
    { name: "mock", label: "Mock", description: "", credentials: [], capabilities: { resume: false }, setup: [] },
  ],
  org_name: "Beispiel GmbH",
  org_description: "",
  llm_available: false,
};

const DRAFT = { id: "a1", slug: "people", display_name: "Runa Zeisig", job_title: "Personal" };

const ROUTES = {
  "/setup/state": FRESH,
  "/templates": [{ id: "t1", name: "Erstlinie Support", description: "Sichtet Tickets.", bundle: { agent: { slug: "support" } } }],
  "POST /setup/engine": { ok: true },
  "POST /setup/org": { ok: true },
  "POST /setup/people": { agent: DRAFT },
  "POST /setup/close": { closed: true },
  "POST /agents/a1/hire": { ...DRAFT, hired_at: "2026-01-01T00:00:00Z" },
  "POST /agents/a1/tasks": { id: "task1" },
  "PATCH /auth/me": { ok: true },
};

beforeEach(() => useGerman());

describe("Einrichtung", () => {
  it("führt eine Administration durch die fünf Fragen einer frischen Organisation", async () => {
    const { calls } = mockFetch(ROUTES);
    renderWithProviders(<Setup me={testPrincipal()} />, { route: "/setup" });
    const next = (name: string | RegExp) => userEvent.click(screen.getByRole("button", { name }));

    // 1 — the person: the name is there, the level is asked.
    expect(await screen.findByText("Schritt 1 von 5 · Über dich")).toBeInTheDocument();
    expect(screen.getByLabelText("Dein Name")).toHaveValue("Test Admin");
    await userEvent.click(screen.getByRole("button", { name: /^Einfach/ }));
    await next("Weiter");
    expect(await screen.findByText("Schritt 2 von 5 · Sprachmodell")).toBeInTheDocument();
    expect(localStorage.getItem("covey.level")).toBe("simple");
    // An unchanged name is not written.
    expect(calls.some((c) => c.startsWith("PATCH"))).toBe(false);

    // 2 — the engine and its credential, from the engine's declaration.
    expect(screen.getByRole("button", { name: /Claude Code/ })).toHaveAttribute("aria-pressed", "true");
    expect(screen.queryByRole("button", { name: /Mock/ })).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Prüfen und weiter" })).toBeDisabled();
    await userEvent.click(screen.getByRole("button", { name: "Abo-Token" }));
    await userEvent.type(screen.getByLabelText("Abo-Token"), "sk-ant-oat-example");
    await next("Prüfen und weiter");

    // 3 — the organisation.
    expect(await screen.findByText("Schritt 3 von 5 · Unternehmen")).toBeInTheDocument();
    expect(screen.getByLabelText("Name der Organisation")).toHaveValue("Beispiel GmbH");
    await userEvent.type(screen.getByLabelText("Beschreibung"), "Wir bauen Fahrräder.");
    await next("Speichern und weiter");

    // 4 — the first colleague: the People department or a template.
    expect(await screen.findByText("Schritt 4 von 5 · Erster Agent")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /Erstlinie Support/ })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Anlegen und weiter" })).toBeDisabled();
    await userEvent.click(screen.getByRole("button", { name: /Personalabteilung/ }));
    expect(screen.getByRole("checkbox")).toBeChecked();
    await next("Anlegen und weiter");

    // 5 — the first task; the draft is hired by the button that says so.
    expect(await screen.findByText("Schritt 5 von 5 · Erste Aufgabe")).toBeInTheDocument();
    expect(screen.getByText("Runa Zeisig ist bereit.")).toBeInTheDocument();
    await userEvent.click(screen.getByRole("button", { name: /Wir suchen jemanden für die Recherche/ }));
    await next("Einstellen und loslegen");

    await waitFor(() => expect(calls.some((c) => c.startsWith("POST") && c.endsWith("/agents/a1/tasks"))).toBe(true));
    const posts = calls.filter((c) => c.startsWith("POST")).map((c) => c.replace(/^POST .*\/api\/v1/, "").split("?")[0]);
    expect(posts).toEqual(["/setup/engine", "/setup/org", "/setup/people", "/agents/a1/hire", "/agents/a1/tasks"]);
  });

  it("lets the first agent be described in one's own words (#906)", async () => {
    localStorage.setItem("covey.level", "standard");
    const RUNA = { id: "a2", slug: "runa", display_name: "Runa" };
    const { calls } = mockFetch({
      ...ROUTES,
      "/setup/state": { ...FRESH, engine_done: true, org_done: true },
      "POST /names/roll": { name: "Runa", slug: "runa" },
      "POST /agents": RUNA,
      "PUT /agents/a2/config": { ok: true },
      "/agents/a2/systems": [],
    });
    renderWithProviders(<Setup me={testPrincipal()} />, { route: "/setup" });
    await screen.findByText("Schritt 4 von 5 · Erster Agent");
    const next = screen.getByRole("button", { name: "Anlegen und weiter" });
    const job = screen.getByLabelText("Was ist sein Auftrag?");
    expect(next).toBeDisabled();
    await userEvent.type(job, "Prüft Rechnungen.");
    expect(next).toBeEnabled();
    // A role chosen in between leaves what was written.
    await userEvent.click(screen.getByRole("button", { name: /Erstlinie Support/ }));
    await userEvent.click(job);
    const sent = vi.mocked(fetch).mock.calls;
    await userEvent.click(next);
    // What it works with comes before its first task (#917).
    await screen.findByText("Schritt 5 von 6 · Womit und wo");
    await userEvent.click(screen.getByRole("button", { name: "Weiter" }));
    expect(await screen.findByText("Runa ist bereit.")).toBeInTheDocument();
    expect(calls.some((c) => c.includes("/instantiate"))).toBe(false);
    const brief = sent.find(([url]) => String(url).endsWith("/agents/a2/config"));
    expect(String(brief?.[1]?.body)).toContain("Prüft Rechnungen.");
  });

  it("lässt jede Frage nach der ersten überspringen und die Einrichtung abschließen", async () => {
    const { calls } = mockFetch(ROUTES);
    renderWithProviders(<Setup me={testPrincipal()} />, { route: "/setup" });

    await screen.findByText("Schritt 1 von 5 · Über dich");
    await userEvent.click(screen.getByRole("button", { name: "Weiter" }));
    for (const n of [2, 3, 4]) {
      await screen.findByText(new RegExp(`Schritt ${n} von 5`));
      await userEvent.click(screen.getByRole("button", { name: "Überspringen" }));
    }
    // Nobody was created: there is nothing to give a task to.
    expect(await screen.findByRole("heading", { name: "Noch ist kein Agent da." })).toBeInTheDocument();
    expect(screen.getByText("0 von 3 erledigt")).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Später" })).toHaveAttribute("href", "/agents");

    await userEvent.click(screen.getByRole("button", { name: "Einrichtung abschließen" }));
    await waitFor(() => expect(calls.some((c) => c.startsWith("POST") && c.endsWith("/setup/close"))).toBe(true));
    expect(calls.filter((c) => c.startsWith("POST"))).toHaveLength(1);
  });

  it("setzt bei der ersten offenen Frage an, wenn jemand wiederkommt", async () => {
    localStorage.setItem("covey.level", "standard");
    mockFetch({ ...ROUTES, "/setup/state": { ...FRESH, engine_done: true } });
    renderWithProviders(<Setup me={testPrincipal()} />, { route: "/setup" });

    expect(await screen.findByText("Schritt 3 von 5 · Unternehmen")).toBeInTheDocument();
    // The step that is done says so instead of asking again.
    await userEvent.click(screen.getByRole("button", { name: "Zurück" }));
    expect(screen.getByText("Ein Zugang ist hinterlegt, der Arbeitsplatz darum herum steht.")).toBeInTheDocument();
  });

  it("zeigt einem Mitglied nur, was es betrifft: Name und Ansicht", async () => {
    const { calls } = mockFetch(ROUTES);
    renderWithProviders(<Setup me={testPrincipal("member")} />, { route: "/setup" });

    expect(await screen.findByText("Schritt 1 von 1 · Über dich")).toBeInTheDocument();
    expect(screen.queryByText("Später")).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Einrichtung abschließen" })).not.toBeInTheDocument();

    await userEvent.clear(screen.getByLabelText("Dein Name"));
    await userEvent.type(screen.getByLabelText("Dein Name"), "Ada Beispiel");
    await userEvent.click(screen.getByRole("button", { name: /^Technisch/ }));
    await userEvent.click(screen.getByRole("button", { name: "Fertig" }));

    await waitFor(() => expect(localStorage.getItem("covey.level")).toBe("tech"));
    expect(calls.filter((c) => !c.startsWith("GET")).map((c) => c.split(" ")[0])).toEqual(["PATCH", "PUT"]);
    // The setup routes answer the manage roles only; a member does not ask.
    expect(calls.some((c) => c.includes("/setup/"))).toBe(false);
  });
});
