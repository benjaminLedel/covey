import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import Connect from "../pages/platform/Connect";
import { mockFetch, renderWithProviders, useGerman } from "../test/render";
import { KontoDialog, KontoZurueck, MeineKonten, weg } from "./Konten";

const GOOGLE = {
  provider: "google", email: "ada@example.org", capabilities: ["mail:read", "mail:write", "calendar:read"], connected_at: "2026-12-01T10:00:00Z", ended: false,
  agents: [{ id: "a1", name: "Mira", org: "Nord", org_id: "o1" }, { id: "x9", name: "Juno", org: "Süd", org_id: "o2" }],
};
const mine = (more: object = {}) => ({ offered: ["google", "microsoft"], capabilities: [], connections: [GOOGLE], ...more });
const AGENTS = [{ id: "a1", display_name: "Mira" }, { id: "a2", display_name: "Theo" }];

const sent = () =>
  vi.mocked(fetch).mock.calls
    .filter(([, init]) => init?.method && init.method !== "GET")
    .map(([url, init]) => [init!.method, String(url).replace("/api/v1", ""), init!.body ? JSON.parse(String(init!.body)) : undefined]);

/* A person's own Google and Microsoft accounts (#985). */
describe("Konten", () => {
  it("tells the operator when covey has no address to come back to", async () => {
    mockFetch({ "/api/v1/me/connections": mine({ connections: [] }) });
    renderWithProviders(<Connect settings={[]} />);
    expect(await screen.findByText(/kennt seine öffentliche Adresse noch nicht/)).toBeInTheDocument();
  });

  beforeEach(() => {
    useGerman();
    vi.restoreAllMocks();
  });

  it("asks what the agent may do and goes on to the provider", async () => {
    mockFetch({ "/api/v1/me/connections": mine({ connections: [] }), "POST /api/v1/me/connections/google": { url: "https://accounts.example/x" } });
    const zu = vi.spyOn(weg, "zu").mockImplementation(() => {});
    renderWithProviders(<KontoDialog provider="google" agent={{ id: "a1", name: "Mira" }} onClose={() => {}} />);
    const go = await screen.findByRole("button", { name: "Weiter zu Google" });
    await waitFor(() => expect(go).toBeEnabled());
    for (const b of ["Mails", "Kalender"]) fireEvent.change(screen.getByLabelText(b), { target: { value: "none" } });
    expect(go).toBeDisabled();
    fireEvent.change(screen.getByLabelText("Mails"), { target: { value: "write" } });
    expect(screen.getByText(/Mails senden und zu Terminen einladen/)).toBeInTheDocument();
    fireEvent.click(go);
    await waitFor(() => expect(zu).toHaveBeenCalledWith("https://accounts.example/x"));
    expect(sent()).toEqual([["POST", "/me/connections/google", { capabilities: ["mail:write"], agent_id: "a1" }]]);
  });

  it("only shares what is connected already", async () => {
    mockFetch({ "/api/v1/me/connections": mine(), "PUT /api/v1/me/connections/google/agents/a2": {} });
    const onClose = vi.fn();
    renderWithProviders(<KontoDialog provider="google" agent={{ id: "a2", name: "Theo" }} onClose={onClose} />);
    fireEvent.click(await screen.findByRole("button", { name: "Für Theo freigeben" }));
    await waitFor(() => expect(onClose).toHaveBeenCalled());
    expect(sent().map((s) => s.slice(0, 2))).toEqual([["PUT", "/me/connections/google/agents/a2"]]);
  });

  it("lists accounts and agents, and disconnects after a second click", async () => {
    let da = true;
    mockFetch({
      "/api/v1/me/connections": () => mine(da ? {} : { connections: [] }),
      "/api/v1/agents": AGENTS,
      "PUT /api/v1/me/connections/google/agents/a2": {},
      "DELETE /api/v1/me/connections/google/agents/x9": {},
      "DELETE /api/v1/me/connections/google": () => { da = false; return { ended: false }; },
    });
    renderWithProviders(<MeineKonten />);
    const g = within(await screen.findByRole("group", { name: "Google" }));
    expect(g.getByText("Mails: Lesen und bearbeiten · Kalender: Nur lesen")).toBeInTheDocument();
    fireEvent.click(await g.findByLabelText("Theo"));
    await waitFor(() => expect(sent()).toHaveLength(1));
    // Shared in another organisation: seen here, and taken back from here.
    await waitFor(() => expect(g.getByLabelText("Juno (Süd)")).toBeEnabled());
    fireEvent.click(g.getByLabelText("Juno (Süd)"));
    await waitFor(() => expect(sent()).toHaveLength(2));
    fireEvent.click(g.getByRole("button", { name: "Trennen" }));
    expect(sent()).toHaveLength(2);
    fireEvent.click(g.getByRole("button", { name: "Wirklich entfernen" }));
    expect(await screen.findByRole("link", { name: "Dort entfernen" })).toHaveAttribute("href", "https://myaccount.google.com/connections");
    expect(sent().map((s) => `${s[0]} ${s[1]}`)).toEqual([
      "PUT /me/connections/google/agents/a2", "DELETE /me/connections/google/agents/x9", "DELETE /me/connections/google",
    ]);
  });

  it("says when the sign-in is over, and nothing where nothing is offered", async () => {
    mockFetch({ "/api/v1/me/connections": mine({ connections: [{ ...GOOGLE, ended: true }] }), "/api/v1/agents": AGENTS });
    const { unmount } = renderWithProviders(<MeineKonten />);
    expect(await screen.findByRole("button", { name: "Neu anmelden" })).toBeInTheDocument();
    unmount();
    mockFetch({ "/api/v1/me/connections": mine({ offered: [], connections: [] }) });
    const { container } = renderWithProviders(<MeineKonten />);
    await waitFor(() => expect(fetch).toHaveBeenCalled());
    expect(container.textContent).toBe("");
  });

  it("finishes the sign-in once with the own session", async () => {
    window.history.replaceState(null, "", "/connect?state=s1&code=c1");
    mockFetch({ "POST /api/v1/me/connections/finish": { connection: GOOGLE, agent_id: "a1" } });
    const { unmount } = renderWithProviders(<KontoZurueck />);
    expect(await screen.findByText("ada@example.org ist verbunden")).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Zum Agenten" })).toHaveAttribute("href", "/team/a1");
    expect(sent()).toEqual([["POST", "/me/connections/finish", { state: "s1", code: "c1" }]]);
    unmount();
    window.history.replaceState(null, "", "/connect?state=s1&error=access_denied");
    mockFetch({});
    renderWithProviders(<KontoZurueck />);
    expect(await screen.findByText("Du hast die Anmeldung abgebrochen.")).toBeInTheDocument();
    window.history.replaceState(null, "", "/");
  });

  it("stores the operator's application without showing the secret", async () => {
    const S = (key: string, value = "", more = {}) => ({ key, value, default: "", ...more });
    mockFetch({ "/api/v1/me/connections": mine({ callback: "https://covey.example.org/api/connect/callback" }),
      "PUT /api/v1/platform/settings/connect.google_client_id": {}, "PUT /api/v1/platform/settings/connect.google_client_secret": {} });
    renderWithProviders(<Connect settings={[S("connect.google_client_id"), S("connect.google_client_secret", "", { secret: true }),
      S("connect.microsoft_client_id", "ms-client"), S("connect.microsoft_client_secret", "", { secret: true, set: true }), S("connect.microsoft_tenant", "common")]} />);
    expect(await screen.findByText("https://covey.example.org/api/connect/callback")).toBeInTheDocument();
    const g = within(screen.getByRole("form", { name: "Google" }));
    expect(g.getByRole("button", { name: "Speichern" })).toBeDisabled();
    fireEvent.change(g.getByLabelText("Client-ID"), { target: { value: " my-client " } });
    fireEvent.change(g.getByLabelText("Client-Geheimnis"), { target: { value: "geheim-geheim" } });
    fireEvent.click(g.getByRole("button", { name: "Speichern" }));
    await waitFor(() => expect(sent()).toHaveLength(2));
    expect(sent().map((s) => s[2])).toEqual([{ value: "my-client" }, { value: "geheim-geheim" }]);
    expect(within(screen.getByRole("form", { name: "Microsoft" })).getByLabelText("Client-Geheimnis")).toHaveAttribute("type", "password");
  });
});
