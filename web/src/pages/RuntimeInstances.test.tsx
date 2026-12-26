import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import RuntimeInstances from "./RuntimeInstances";
import i18n from "../i18n";
import { control, mockFetch, refuse, renderWithProviders, useGerman } from "../test/render";

beforeEach(() => useGerman());

const cred = (extra = {}) => ({
  ord: 0, kind: "api_key", secret_key: "ANTHROPIC_API_KEY", secret_slot: 0, label: "Team key",
  limit: { amount: 0, unit: "usd", window_secs: 0 }, usage: { ord: 0, usd: 0, tokens: 0, runs: 0 },
  window_secs: 18000, metered: true, ...extra,
});
const seat = (extra = {}) => ({
  id: "r1", engine: "claude-code", display_name: "Team seat", model: "", env: {}, base_url: "", models: [], effort_levels: [],
  creds: [cred()], bindings: [], can_carry_blocking: true, ...extra,
});
const engine = {
  name: "claude-code", label: "Claude Code",
  credentials: [
    { kind: "api_key", label: "API key", secret: "ANTHROPIC_API_KEY" },
    { kind: "subscription", label: "Subscription", secret: "CLAUDE_CODE_OAUTH_TOKEN" },
  ],
};
const agents = [
  { id: "a1", slug: "ada", display_name: "Ada", runtime: "claude-code", runtime_id: "r1" },
  { id: "a2", slug: "grace", display_name: "Grace", runtime: "claude-code", runtime_id: "r2" },
];
const base = {
  "/api/v1/org/config-source": { managed: false, mine: false, key_gone: false },
  "/api/v1/runtime-instances": [seat()],
  "/api/v1/runtimes": [engine],
  "/api/v1/agents": agents,
  "/api/v1/secrets": [{ key: "ANTHROPIC_API_KEY", values: [{ slot: 0, prefix: "sk-a" }, { slot: 1, prefix: "sk-b" }] }],
};
const CRED = "/api/v1/runtime-instances/r1/credentials/0";
const card = async () => (await screen.findByText("Team seat")).closest(".card") as HTMLElement;
const button = (within_: HTMLElement, name: string | RegExp) => within(within_).getByRole("button", { name });

describe("Seats an agent works on", () => {
  it("shows who sits here, and moves an agent that runs this engine on a foreign seat", async () => {
    const { sent } = mockFetch({ ...base, "POST /api/v1/agents/a2/runtime-instance": {} });
    renderWithProviders(<RuntimeInstances canEdit />);
    const c = await card();
    await within(c).findByText("Ada");
    expect(within(c).queryByRole("button", { name: "Ada hierher umziehen" })).toBeNull();
    fireEvent.click(button(c, "Grace hierher umziehen"));
    await waitFor(() => expect(sent).toEqual([{ method: "POST", path: "/agents/a2/runtime-instance", body: { runtime_id: "r1" } }]));
  });

  it("deletes a seat only after the question that names it", async () => {
    let seats = [seat()];
    const { sent } = mockFetch({
      ...base,
      "/api/v1/runtime-instances": () => seats,
      "DELETE /api/v1/runtime-instances/r1": () => {
        seats = [];
        return {};
      },
    });
    const ask = vi.fn(() => false);
    vi.stubGlobal("confirm", ask);
    renderWithProviders(<RuntimeInstances canEdit />);
    const remove = within(await card()).getAllByRole("button", { name: "Löschen" })[0];
    fireEvent.click(remove);
    expect(ask).toHaveBeenCalledWith(expect.stringContaining("Platz „Team seat“ wirklich löschen?"));
    expect(sent).toEqual([]);
    ask.mockReturnValue(true);
    fireEvent.click(remove);
    expect(await screen.findByText("Noch keine Plätze angelegt.")).toBeInTheDocument();
  });

  it("creates one with an engine and a name", async () => {
    const { sent } = mockFetch({ ...base, "/api/v1/runtime-instances": [], "POST /api/v1/runtime-instances": seat() });
    renderWithProviders(<RuntimeInstances canEdit />);
    await screen.findByText("Noch keine Plätze angelegt.");
    fireEvent.click(screen.getByRole("button", { name: "Platz anlegen" }));
    await screen.findByRole("option", { name: "Claude Code" });
    fireEvent.change(control("Bezeichnung"), { target: { value: "Night seat" } });
    fireEvent.click(screen.getByRole("button", { name: "Anlegen" }));
    expect(sent).toEqual([]);
    fireEvent.change(control("Engine"), { target: { value: "claude-code" } });
    fireEvent.click(screen.getByRole("button", { name: "Anlegen" }));
    await waitFor(() => expect(sent.map((s) => s.body)).toEqual([{ engine: "claude-code", display_name: "Night seat" }]));
  });

  it("adds a credential from a stored secret, and not one that is not stored", async () => {
    const { sent } = mockFetch({ ...base, "/api/v1/runtime-instances": [seat({ creds: [] })], "POST /api/v1/runtime-instances/r1/credentials": { ok: true, ord: 0 } });
    renderWithProviders(<RuntimeInstances canEdit />);
    const c = await card();
    expect(c).toHaveTextContent("Keine Kapazität hinterlegt");
    await waitFor(() => expect(c).toHaveTextContent("Claude Code"));
    fireEvent.click(button(c, "Kapazität hinzufügen"));
    fireEvent.change(control("Art"), { target: { value: "subscription" } });
    expect(c).toHaveTextContent("Unter Secrets ist kein Schlüssel „CLAUDE_CODE_OAUTH_TOKEN“ hinterlegt");
    expect(button(c, "Hinzufügen")).toBeDisabled();
    fireEvent.change(control("Art"), { target: { value: "api_key" } });
    fireEvent.change(control("Wert"), { target: { value: "1" } });
    fireEvent.click(button(c, "Hinzufügen"));
    await waitFor(() => expect(sent.map((s) => s.body)).toEqual([{ kind: "api_key", secret_key: "ANTHROPIC_API_KEY", secret_slot: 1, label: "" }]));
  });

  it("pauses a credential and releases a parked one", async () => {
    const parked = cred({ cooldown_until: new Date(Date.now() + 3600_000).toISOString(), cooldown_reason: "rate limit" });
    const { sent } = mockFetch({ ...base, "/api/v1/runtime-instances": [seat({ creds: [parked] })], [`PATCH ${CRED}`]: { ok: true } });
    renderWithProviders(<RuntimeInstances canEdit />);
    const c = await card();
    expect(within(c).getByText(/^geparkt bis/)).toHaveAttribute("title", "rate limit");
    fireEvent.click(button(c, "freigeben"));
    fireEvent.click(button(c, "pausieren"));
    await waitFor(() => expect(sent.map((s) => s.body)).toEqual([{ cooldown: false }, { paused: true }]));
  });

  it.each(["de", "en"])("shows what was used with one currency sign (%s)", async (lang) => {
    await i18n.changeLanguage(lang);
    const used = cred({ limit: { amount: 0, unit: "", window_secs: 0 }, usage: { ord: 0, usd: 12.3, tokens: 5, runs: 1 } });
    mockFetch({ ...base, "/api/v1/runtime-instances": [seat({ creds: [used] })] });
    renderWithProviders(<RuntimeInstances canEdit />);
    expect((await card()).textContent!.match(/\$/g)).toHaveLength(1);
  });

  it("says why a seat stays as it is", async () => {
    vi.stubGlobal("confirm", () => true);
    mockFetch({
      ...base,
      "DELETE /api/v1/runtime-instances/r1": refuse(409, "Ada sits here"),
      "POST /api/v1/agents/a2/runtime-instance": refuse(409, "Grace is working"),
      "POST /api/v1/runtime-instances/r1/credentials": refuse(400, "key is taken"),
      "POST /api/v1/runtime-instances": refuse(409, "name is taken"),
    });
    renderWithProviders(<RuntimeInstances canEdit />);
    const c = await card();
    fireEvent.click(screen.getByRole("button", { name: "Platz anlegen" }));
    await screen.findByRole("option", { name: "Claude Code" });
    fireEvent.change(control("Bezeichnung"), { target: { value: "Night seat" } });
    fireEvent.change(control("Engine"), { target: { value: "claude-code" } });
    fireEvent.click(screen.getByRole("button", { name: "Anlegen" }));
    expect(await screen.findByText("name is taken")).toBeInTheDocument();
    fireEvent.click(await within(c).findByRole("button", { name: "Grace hierher umziehen" }));
    expect(await within(c).findByText("Grace is working")).toBeInTheDocument();
    fireEvent.click(within(c).getAllByRole("button", { name: "Löschen" })[0]);
    expect(await within(c).findByText("Ada sits here")).toBeInTheDocument();
    fireEvent.click(button(c, "Kapazität hinzufügen"));
    await waitFor(() => expect(button(c, "Hinzufügen")).toBeEnabled());
    fireEvent.click(button(c, "Hinzufügen"));
    expect(await within(c).findByText("key is taken")).toBeInTheDocument();
  });

  it("says why a credential stays as it is, and only about the last thing asked", async () => {
    vi.stubGlobal("confirm", () => true);
    let why = "may not pause";
    const parked = cred({ cooldown_until: new Date(Date.now() + 3600_000).toISOString(), cooldown_reason: "" });
    mockFetch({ ...base, "/api/v1/runtime-instances": [seat({ creds: [parked] })], [`PATCH ${CRED}`]: () => refuse(403, why), [`DELETE ${CRED}`]: refuse(409, "last one") });
    renderWithProviders(<RuntimeInstances canEdit />);
    const c = await card();
    fireEvent.click(button(c, "pausieren"));
    await waitFor(() => expect(within(c).getByRole("alert")).toHaveTextContent("may not pause"));
    why = "may not release";
    fireEvent.click(button(c, "freigeben"));
    await waitFor(() => expect(within(c).getByRole("alert")).toHaveTextContent("may not release"));
    fireEvent.click(within(c).getAllByRole("button", { name: "Löschen" })[1]);
    await waitFor(() => expect(within(c).getByRole("alert")).toHaveTextContent("last one"));
    why = "too high";
    fireEvent.click(button(c, "Limit"));
    fireEvent.click(button(c, "Limit speichern"));
    expect(await within(c).findByText("too high")).toBeInTheDocument();
  });

  it("sets a limit in the unit the credential is paid in", async () => {
    const { sent } = mockFetch({ ...base, "/api/v1/runtime-instances": [seat({ creds: [cred({ kind: "subscription", metered: false, limit: { amount: 0, unit: "", window_secs: 0 } })] })], [`PATCH ${CRED}`]: { ok: true } });
    renderWithProviders(<RuntimeInstances canEdit />);
    const c = await card();
    fireEvent.click(button(c, "Limit"));
    expect(control("Einheit")).toHaveValue("tokens");
    fireEvent.change(control("Höchstwert"), { target: { value: "2000000" } });
    fireEvent.change(control("Fenster (h)"), { target: { value: "24" } });
    fireEvent.click(button(c, "Limit speichern"));
    await waitFor(() => expect(sent.map((s) => s.body)).toEqual([{ limit: { amount: 2_000_000, unit: "tokens", window_secs: 86_400 } }]));
  });

  it("reads a decimal comma, and never turns what is no number into no limit", async () => {
    const { sent } = mockFetch({ ...base, [`PATCH ${CRED}`]: refuse(400, "not now") });
    renderWithProviders(<RuntimeInstances canEdit />);
    const c = await card();
    fireEvent.click(button(c, "Limit"));
    const save = () => fireEvent.click(button(c, "Limit speichern"));
    for (const [amount, hours] of [["1.234,50", "5"], ["12", "five"]]) {
      fireEvent.change(control("Höchstwert"), { target: { value: amount } });
      fireEvent.change(control("Fenster (h)"), { target: { value: hours } });
      save();
      expect(within(c).getByRole("alert")).toHaveTextContent("Das ist keine eindeutige Zahl");
    }
    expect(control("Fenster (h)")).toBeInvalid();
    expect(control("Höchstwert")).toBeValid();
    expect(sent).toEqual([]);
    fireEvent.change(control("Höchstwert"), { target: { value: "12,50" } });
    fireEvent.change(control("Fenster (h)"), { target: { value: "1,5" } });
    save();
    await waitFor(() => expect(sent).toHaveLength(1));
    // An empty field is how a limit is removed.
    fireEvent.change(control("Höchstwert"), { target: { value: "" } });
    await waitFor(() => expect(button(c, "Limit speichern")).toBeEnabled());
    save();
    await waitFor(() => expect(sent.map((s) => s.body)).toEqual([
      { limit: { amount: 12.5, unit: "usd", window_secs: 5400 } },
      { limit: { amount: 0, unit: "usd", window_secs: 5400 } },
    ]));
  });

  it("sends the slot it shows after another kind was picked", async () => {
    const { sent } = mockFetch({
      ...base,
      "/api/v1/secrets": [...base["/api/v1/secrets"], { key: "CLAUDE_CODE_OAUTH_TOKEN", values: [{ slot: 2, prefix: "tok" }] }],
      "POST /api/v1/runtime-instances/r1/credentials": { ok: true, ord: 1 },
    });
    renderWithProviders(<RuntimeInstances canEdit />);
    const c = await card();
    await waitFor(() => expect(c).toHaveTextContent("Claude Code"));
    fireEvent.click(button(c, "Kapazität hinzufügen"));
    fireEvent.change(control("Wert"), { target: { value: "1" } });
    fireEvent.change(control("Art"), { target: { value: "subscription" } });
    expect(control("Wert")).toHaveValue("2");
    fireEvent.click(button(c, "Hinzufügen"));
    await waitFor(() => expect(sent.map((s) => s.body)).toEqual([{ kind: "subscription", secret_key: "CLAUDE_CODE_OAUTH_TOKEN", secret_slot: 2, label: "" }]));
  });

  it("names the line of the environment that is no assignment, and the server's objection", async () => {
    const { sent } = mockFetch({
      ...base,
      "/api/v1/runtime-instances": [seat({ env: { TZ: "UTC" } })],
      "PUT /api/v1/runtime-instances/r1/env": refuse(400, "PATH is set by the platform"),
    });
    renderWithProviders(<RuntimeInstances canEdit />);
    const c = await card();
    fireEvent.click(button(c, "Umgebung (1)"));
    const text = control("Umgebungsvariablen der Sandbox");
    fireEvent.change(text, { target: { value: "TZ=UTC\nnonsense" } });
    fireEvent.click(button(c, "Umgebung speichern"));
    expect(c).toHaveTextContent("Zeile 2 hat nicht die Form NAME=Wert.");
    expect(sent).toEqual([]);
    fireEvent.change(text, { target: { value: "TZ=UTC\nPATH=/x" } });
    fireEvent.click(button(c, "Umgebung speichern"));
    expect(await screen.findByText("PATH is set by the platform")).toBeInTheDocument();
    expect(sent[0].body).toEqual({ env: { TZ: "UTC", PATH: "/x" } });
  });

  it("lets a gateway engine's address be changed, and shows the refusal", async () => {
    const { sent } = mockFetch({
      ...base,
      "/api/v1/runtimes": [{ ...engine, endpoint: { default: "https://gateway.example.org" } }],
      "PUT /api/v1/runtime-instances/r1/endpoint": refuse(400, "address must be https"),
    });
    renderWithProviders(<RuntimeInstances canEdit />);
    const c = await card();
    fireEvent.click(await within(c).findByRole("button", { name: "Endpunkt" }));
    fireEvent.change(control("Adresse der Instanz"), { target: { value: " http://gateway.example.net " } });
    fireEvent.change(control("Modelle, die dort laufen"), { target: { value: "small\nlarge" } });
    fireEvent.click(button(c, "Endpunkt speichern"));
    expect(await screen.findByText("address must be https")).toBeInTheDocument();
    expect(sent[0].body).toMatchObject({ base_url: "http://gateway.example.net", models: ["small", "large"] });
  });

  it("prefers the provider's own number and says what an amount on a subscription means", async () => {
    mockFetch({
      ...base,
      "/api/v1/runtime-instances": [
        seat({
          can_carry_blocking: false,
          bindings: [{ agent_id: "a1", ord: 0, reason: "limit", bound_at: "" }],
          creds: [cred({ metered: false, usage: { ord: 0, usd: 3, tokens: 1200, runs: 2 }, limit: { amount: 5000, unit: "tokens", window_secs: 86400 }, window_secs: 86400, reported: { window_percent: 93, week_percent: -1, stale: true } })],
        }),
      ],
    });
    renderWithProviders(<RuntimeInstances canEdit={false} />);
    const c = await card();
    expect(c).toHaveTextContent("vom Anbieter gemeldet: 93 % im Fenster, — % in der Woche");
    expect(c).toHaveTextContent("1.200 von 5.000 in 1 d (geschätzt)");
    expect(c).toHaveTextContent("Der Betrag ist ein Listenpreis-Äquivalent");
    expect(c).toHaveTextContent("kein Resume");
    expect(await within(c).findByTitle(/ausgewichen — die eigene Kapazität war im Limit/)).toHaveTextContent("Ada");
    // Without the right to edit there is nothing to change here.
    for (const name of ["Löschen", "Limit", "pausieren", "Kapazität hinzufügen"]) {
      expect(within(c).queryByRole("button", { name })).toBeNull();
    }
    expect(screen.queryByRole("button", { name: "Platz anlegen" })).toBeNull();
  });
});
