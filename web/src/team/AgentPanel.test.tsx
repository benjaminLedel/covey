import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import Thread from "./Thread";
import { arbeitsweisen, mitAbschnitt, ohneAbschnitt, ohneZugang, taktZeile } from "./AgentProfil";
import { setLevel } from "../level";
import { mockFetch, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());
afterEach(() => vi.unstubAllGlobals());

const AGENT = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";

const routes = (access: string, mehr: Record<string, unknown> = {}) => ({
  [`/api/v1/agents/${AGENT}/thread`]: { entries: [], pending: false, tasks: [], marks: {} },
  [`/api/v1/agents/${AGENT}/config`]: {
    version: 7,
    files: {
      "SOUL.md": "# Ada\n\nDu beantwortest Anfragen zur Rechnung.",
      "PLAYBOOKS.md": "# Playbooks\n\n## Rechnung prüfen\n\nErst die Nummer.\n\n## Nach oben melden\n\nWas aufhält.\n",
      "ACCESS.md": "- system: zammad scope: read,write\n",
      "HEARTBEAT.md": "- täglich: 09:00 titel: Postfach sichten aufgabe: Neue Anfragen ansehen\n",
    },
    compiled_prompt: "",
    created_at: "2026-09-26T10:00:00Z",
  },
  [`/api/v1/agents/${AGENT}/systems`]: [
    { name: "zammad", label: "Zammad", kind: "builtin", enabled: true, access: true, scopes: ["read", "write"] },
  ],
  [`/api/v1/agents/${AGENT}/heartbeats`]: [
    { name: "Postfach sichten", task: "Neue Anfragen ansehen", daily_at: "09:00", in_window: true, last_fired_at: "", next_run: "2026-09-27T09:00:00Z", pending: false },
  ],
  "/api/v1/guardrails": [
    { id: "g1", scope_level: "global", rule_type: "require_approval", pattern: "email.send", params: {}, enabled: true, created_at: "" },
    { id: "g2", scope_level: "global", rule_type: "deny_action", pattern: "zammad.delete", params: {}, enabled: true, created_at: "" },
  ],
  [`/api/v1/agents/${AGENT}`]: { id: AGENT, slug: "ada", display_name: "Ada", status: "sleeping", access, job_title: "Kundendienst", model: "modell-x", runtime: "claude-code", budget_usd: 0 },
  ...mehr,
});

/* A wide window, as the panel's default asks the browser. */
const weit = (an: boolean) =>
  vi.stubGlobal("matchMedia", (q: string) => ({
    matches: an && q.includes("min-width"),
    media: q,
    addEventListener: () => {},
    removeEventListener: () => {},
  }));

describe("AgentPanel", () => {
  it("öffnet sich am Namen im Kopf und schließt wieder", async () => {
    mockFetch(routes("own"));
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
    const name = await screen.findByRole("button", { name: "Ada" });
    expect(name).toHaveAttribute("aria-expanded", "false");
    fireEvent.click(name);
    const panel = await screen.findByRole("complementary", { name: "Alles zu Ada" });
    fireEvent.click(within(panel).getByRole("button", { name: "Seitenleiste schließen" }));
    expect(screen.queryByRole("complementary")).not.toBeInTheDocument();
  });

  it("zeigt mit reinem Metadaten-Zugriff nur das Profil, auch wenn die Adresse mehr verlangt", async () => {
    mockFetch(routes("meta"));
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal("member")} />, { route: "/?panel=dateien" });
    const panel = await screen.findByRole("complementary", { name: "Alles zu Ada" });
    const tabs = [...panel.querySelectorAll(".tm-panel-tab")].map((b) => b.textContent);
    expect(tabs).toEqual(["Profil"]);
  });

  it("öffnet den Reiter, den die Adresse nennt", async () => {
    mockFetch(routes("own", { [`/api/v1/agents/${AGENT}/backlog`]: [] }));
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />, { route: "/?panel=aufgaben" });
    const panel = await screen.findByRole("complementary", { name: "Alles zu Ada" });
    expect(within(panel).getByRole("button", { name: "Aufgaben" })).toHaveAttribute("aria-current", "page");
  });

  it("ist auf einem breiten Fenster von sich aus offen und merkt sich das Schließen (#864)", async () => {
    weit(true);
    mockFetch(routes("own"));
    const { unmount } = renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
    const panel = await screen.findByRole("complementary", { name: "Alles zu Ada" });
    fireEvent.click(within(panel).getByRole("button", { name: "Seitenleiste schließen" }));
    expect(screen.queryByRole("complementary")).not.toBeInTheDocument();
    unmount();
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
    await screen.findByRole("button", { name: "Ada" });
    expect(screen.queryByRole("complementary")).not.toBeInTheDocument();
  });

  it("hat die Aufgaben als Reiter der Seitenleiste, nicht als Knopf im Kopf (#939), nichts klebt über den Nachrichten (#864)", async () => {
    mockFetch(
      routes("own", {
        [`/api/v1/agents/${AGENT}/thread`]: {
          entries: [],
          pending: false,
          marks: {},
          tasks: [{ id: "t1", title: "Export prüfen", state: "in_progress", origin: "chat", created_at: "2026-09-26T10:00:00Z", updated_at: "2026-09-26T10:00:00Z" }],
        },
        [`/api/v1/agents/${AGENT}/backlog`]: [
          { id: "t1", agent_id: AGENT, title: "Export prüfen", body: "", state: "in_progress", priority: 0, origin: "chat", created_at: "2026-09-26T10:00:00Z", updated_at: "2026-09-26T10:00:00Z" },
          { id: "t2", agent_id: AGENT, title: "Mahnung entwerfen", body: "", state: "open", priority: 0, origin: "manual", created_at: "2026-09-26T10:00:00Z", updated_at: "2026-09-26T10:00:00Z" },
          { id: "t3", agent_id: AGENT, title: "Rechnung 4711", body: "", state: "done", priority: 0, origin: "chat", created_at: "2026-09-25T10:00:00Z", updated_at: "2026-09-25T10:00:00Z" },
        ],
        "/api/v1/org/running": [],
        [`POST /api/v1/agents/${AGENT}/tasks`]: { id: "t4" },
      }),
    );
    const { container } = renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />);
    const kopf = (await screen.findByRole("button", { name: "Im Verlauf suchen" })).closest("header")!;
    expect(within(kopf).queryByRole("button", { name: "Aufgaben" })).toBeNull();
    fireEvent.click(within(kopf).getByRole("button", { name: "Seitenleiste öffnen" }));
    fireEvent.click(within(await screen.findByRole("complementary", { name: "Alles zu Ada" })).getByRole("button", { name: "Aufgaben" }));
    expect(container.querySelector(".tm-vorgaenge-flaeche")).toBeNull();
    const panel = await screen.findByRole("complementary", { name: "Alles zu Ada" });
    const laeuft = await within(panel).findByRole("region", { name: "Läuft gerade" });
    expect(within(laeuft).getByText("Export prüfen")).toBeInTheDocument();
    expect(within(within(panel).getByRole("region", { name: "Offen" })).getByText("Mahnung entwerfen")).toBeInTheDocument();
    expect(within(within(panel).getByRole("region", { name: "Zuletzt erledigt" })).getByText("Rechnung 4711")).toBeInTheDocument();

    /* A task can be given from here. */
    fireEvent.change(within(panel).getByLabelText("Neue Aufgabe für Ada"), { target: { value: "Beleg ablegen" } });
    fireEvent.click(within(panel).getByRole("button", { name: "Anlegen" }));
    const gesendet = () => vi.mocked(fetch).mock.calls.find(([url, init]) => String(url).endsWith("/tasks") && init?.method === "POST");
    await waitFor(() => expect(gesendet()).toBeDefined());
    expect(JSON.parse(String(gesendet()![1]!.body))).toEqual({ title: "Beleg ablegen", body: "" });
  });

  it("zeigt das Profil als ein Blatt und die übrigen Einstellungen je nach Ansicht (#864)", async () => {
    mockFetch(routes("own"));
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />, { route: "/?panel=profil" });
    const panel = await screen.findByRole("complementary", { name: "Alles zu Ada" });
    /* The sheet: brief, ways of working, access, schedule, what it may do. */
    expect(await within(panel).findByText("Du beantwortest Anfragen zur Rechnung.")).toBeInTheDocument();
    const wege = within(panel).getByRole("region", { name: "Arbeitsweisen" });
    expect(within(wege).getByText("Rechnung prüfen")).toBeInTheDocument();
    expect(within(wege).getByText("Nach oben melden")).toBeInTheDocument();
    expect(await within(within(panel).getByRole("region", { name: "Zugänge" })).findByText("Zammad")).toBeInTheDocument();
    expect(await within(within(panel).getByRole("region", { name: "Regelmäßig" })).findByText("Postfach sichten")).toBeInTheDocument();
    const darf = within(panel).getByRole("region", { name: "Was Ada darf" });
    expect(await within(darf).findByText("email.send")).toBeInTheDocument();
    expect(within(darf).getByText("zammad.delete")).toBeInTheDocument();
    expect(within(panel).getByText(/Stand 7\./)).toBeInTheDocument();
    /* Not the settings page embedded. */
    expect(panel.querySelector(".settings-panes")).toBeNull();

    /* standard: one quiet link; the model is said, the full page is not offered. */
    expect(within(panel).getByText("modell-x")).toBeInTheDocument();
    expect(within(panel).queryByRole("link", { name: "Ganze Seite öffnen" })).not.toBeInTheDocument();
    fireEvent.click(within(panel).getByRole("button", { name: "Weitere Einstellungen" }));
    expect(within(panel).getByRole("button", { name: "Zeitplan" })).toBeInTheDocument();

    /* simple: neither the model nor the further settings. */
    setLevel("simple");
    await waitFor(() => expect(within(panel).queryByText("modell-x")).not.toBeInTheDocument());
    expect(within(panel).queryByRole("button", { name: "Weitere Einstellungen" })).not.toBeInTheDocument();
    expect(within(panel).queryByRole("button", { name: "Zeitplan" })).not.toBeInTheDocument();

    /* tech: the engine, the areas listed, the files as text, the full page. */
    setLevel("tech");
    expect(await within(panel).findByText("claude-code · modell-x")).toBeInTheDocument();
    expect(within(panel).getByRole("link", { name: "Ganze Seite öffnen" })).toHaveAttribute("href", `/agents/${AGENT}`);
    expect(within(panel).getByRole("button", { name: "Zeitplan" })).toBeInTheDocument();
    fireEvent.click(within(panel).getByRole("button", { name: "Als Markdown ansehen" }));
    expect(within(panel).getByText("ACCESS.md")).toBeInTheDocument();
    expect(within(panel).getByText(/system: zammad scope: read,write/)).toBeInTheDocument();
  });

  it("speichert eine entfernte Arbeitsweise als neue Fassung von PLAYBOOKS.md (#864)", async () => {
    const r = routes("own");
    mockFetch({ ...r, [`PUT /api/v1/agents/${AGENT}/config`]: r[`/api/v1/agents/${AGENT}/config`] });
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />, { route: "/?panel=profil" });
    const panel = await screen.findByRole("complementary", { name: "Alles zu Ada" });
    const wege = await within(panel).findByRole("region", { name: "Arbeitsweisen" });
    const zeile = (await within(wege).findByText("Rechnung prüfen")).closest(".tm-sekt-zeile") as HTMLElement;
    fireEvent.click(within(zeile).getByRole("button", { name: "Entfernen" }));
    fireEvent.click(within(zeile).getByRole("button", { name: "Wirklich entfernen" }));
    const gesendet = () => vi.mocked(fetch).mock.calls.find(([url, init]) => String(url).endsWith("/config") && init?.method === "PUT");
    await waitFor(() => expect(gesendet()).toBeDefined());
    const files = JSON.parse(String(gesendet()![1]!.body)).files;
    expect(files["PLAYBOOKS.md"]).toBe("# Playbooks\n\n## Nach oben melden\n\nWas aufhält.\n");
    expect(files["SOUL.md"]).toContain("Rechnung");
  });

  it("lässt das Verhältnis zum Gespräch frei verschieben und merkt es sich (#883)", async () => {
    weit(true);
    mockFetch(routes("own"));
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />, { route: "/?panel=profil" });
    const panel = await screen.findByRole("complementary", { name: "Alles zu Ada" });
    Object.defineProperty(panel.parentElement!, "clientWidth", { value: 1400, configurable: true });
    const griff = within(panel).getByRole("separator", { name: "Breite der Seitenleiste" });
    const breite = () => panel.style.getPropertyValue("--panel-breite");
    /* Past the old limit of 760, up to what the conversation needs. */
    for (let i = 0; i < 60; i++) fireEvent.keyDown(griff, { key: "ArrowLeft" });
    expect(breite()).toBe("1060px");
    for (let i = 0; i < 60; i++) fireEvent.keyDown(griff, { key: "ArrowRight" });
    expect(breite()).toBe("320px");
    expect(localStorage.getItem("covey.panel.width")).toBe("320");
    fireEvent.doubleClick(griff);
    expect(breite()).toBe("440px");
  });

  it("ändert eine bestehende Arbeitsweise an ihrer Stelle (#881)", async () => {
    const r = routes("own");
    mockFetch({ ...r, [`PUT /api/v1/agents/${AGENT}/config`]: r[`/api/v1/agents/${AGENT}/config`] });
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />, { route: "/?panel=profil" });
    const panel = await screen.findByRole("complementary", { name: "Alles zu Ada" });
    const wege = await within(panel).findByRole("region", { name: "Arbeitsweisen" });
    /* The name unfolds what it says. */
    fireEvent.click(await within(wege).findByRole("button", { name: "Nach oben melden" }));
    expect(within(wege).getByText("Was aufhält.")).toBeInTheDocument();
    const zeile = within(wege).getByText("Nach oben melden").closest(".tm-sekt-zeile") as HTMLElement;
    fireEvent.click(within(zeile).getByRole("button", { name: "Ändern" }));
    const feld = within(wege).getByLabelText("Wie Ada dabei vorgeht");
    expect(feld).toHaveValue("Was aufhält.");
    expect(within(wege).getByRole("button", { name: "Speichern" })).toBeDisabled();
    fireEvent.change(feld, { target: { value: "Was länger als einen Tag aufhält." } });
    fireEvent.click(within(wege).getByRole("button", { name: "Speichern" }));
    const gesendet = () => vi.mocked(fetch).mock.calls.find(([url, init]) => String(url).endsWith("/config") && init?.method === "PUT");
    await waitFor(() => expect(gesendet()).toBeDefined());
    const text = JSON.parse(String(gesendet()![1]!.body)).files["PLAYBOOKS.md"];
    expect(text).toContain("## Rechnung prüfen");
    expect(text).toMatch(/## Nach oben melden\n\nWas länger als einen Tag aufhält\.\n$/);
  });

  it("verbindet ein System vom Agenten aus, mit ihm schon ausgewählt (#882)", async () => {
    mockFetch({
      ...routes("own"),
      [`/api/v1/agents/${AGENT}/systems`]: [
        { name: "jira", label: "Jira", kind: "builtin", enabled: true, access: false },
        { name: "github", label: "GitHub", kind: "builtin", enabled: false, access: false },
      ],
      "/api/v1/targets/jira/setup": {
        name: "jira",
        label: "Jira",
        enabled: true,
        credentials: [{ key: "jira_token", kind: "token", stored: true, optional: false }],
        scopes: ["read", "write", "comment"],
        agents: [{ id: AGENT, slug: "ada", display_name: "Ada", access: false }],
        webhook: { supported: false, secret_set: false },
        probe: false,
      },
      [`PUT /api/v1/agents/${AGENT}/config`]: { ok: true },
      [`PUT /api/v1/secrets/jira_token/agents/${AGENT}`]: { ok: true },
    });
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal()} />, { route: "/?panel=werkzeuge" });
    fireEvent.click(await screen.findByRole("button", { name: "Jira: Verbinden" }));
    /* What is set up is skipped: the assistant opens on the access. */
    expect(await screen.findByRole("combobox")).toHaveValue(AGENT);
    const geben = screen.getByRole("button", { name: "Zugang geben" });
    await waitFor(() => expect(geben).toBeEnabled());
    fireEvent.click(geben);
    const puts = () => vi.mocked(fetch).mock.calls.filter(([, init]) => init?.method === "PUT");
    await waitFor(() => expect(puts()).toHaveLength(2));
    expect(JSON.parse(String(puts()[0][1]!.body)).files["ACCESS.md"]).toContain("- system: jira scope: read,write");
    expect(String(puts()[1][0])).toBe(`/api/v1/secrets/jira_token/agents/${AGENT}`);
  });

  it("bietet das Verbinden nur an, wo es gelingen kann (#882)", async () => {
    mockFetch({
      ...routes("own"),
      [`/api/v1/agents/${AGENT}/systems`]: [
        { name: "jira", label: "Jira", kind: "builtin", enabled: true, access: false },
        { name: "github", label: "GitHub", kind: "builtin", enabled: false, access: false },
      ],
    });
    renderWithProviders(<Thread agentId={AGENT} me={testPrincipal("agent_owner")} />, { route: "/?panel=werkzeuge" });
    expect(await screen.findByRole("button", { name: "Jira: Verbinden" })).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "GitHub: Verbinden" })).not.toBeInTheDocument();
    expect(screen.getByText(/Das kann jemand mit der Rolle Org-Admin/)).toBeInTheDocument();
  });
});

describe("the files behind the profile's sections", () => {
  it("reads the ways of working off the second-level headings, not off fenced code", () => {
    const text = "# Playbooks\n\n## Eins\n\n```\n## kein Abschnitt\n```\n\n### Unterpunkt\n\n## Zwei\n\nText\n";
    const wege = arbeitsweisen(text);
    expect(wege.map((w) => w.titel)).toEqual(["Eins", "Zwei"]);
    expect(ohneAbschnitt(text, wege[0])).toBe("# Playbooks\n\n## Zwei\n\nText\n");
    expect(mitAbschnitt("", "Neu", "So.")).toBe("# Playbooks\n\n## Neu\n\nSo.\n");
  });

  it("removes exactly the access line of one system", () => {
    expect(ohneZugang("- system: zammad scope: read\n- system: zammad-test scope: read\n", "zammad")).toBe(
      "- system: zammad-test scope: read\n",
    );
  });

  it("says so where the browser is taken away, which every agent has (#949)", () => {
    expect(ohneZugang("- system: browser\n- system: zammad scope: read\n", "browser")).toBe(
      "- system: zammad scope: read\n- system: browser scope: none\n",
    );
    expect(ohneZugang("", "browser")).toBe("- system: browser scope: none\n");
  });

  it("finds a heartbeat's line only where exactly one carries the title", () => {
    const text = "- alle: 1h titel: Postfach aufgabe: Postfach sichten und sortieren\n- täglich: 09:00 titel: Bericht aufgabe: Schreiben\n";
    expect(taktZeile(text, "Bericht")).toBe(1);
    expect(taktZeile(text, "Postfach")).toBe(0);
    expect(taktZeile(text + "- alle: 2h titel: Bericht aufgabe: Noch einer\n", "Bericht")).toBe(-1);
    expect(taktZeile(text, "Fehlt")).toBe(-1);
  });
});
