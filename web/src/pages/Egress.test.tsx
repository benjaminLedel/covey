import { describe, it, expect, beforeEach } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import Egress from "./Egress";
import { control, mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../test/render";

describe("Egress-Status pro Runner (#448)", () => {
  beforeEach(() => useGerman());

  it("nennt Runner, auf denen nichts erzwungen wird, statt nur „erzwungen“ zu sagen", async () => {
    mockFetch({
      "/api/v1/egress/stats": { allowed_24h: 0, blocked_24h: 0, top_blocked: [] },
      "/api/v1/egress/templates": [],
      "/api/v1/egress/builtins": [],
      "/api/v1/egress": {
        enforced: true,
        open: false,
        defaults: [],
        env: [],
        runners: [
          { id: "r1", name: "Build host", egress: "off", enforced: false },
          { id: "r2", name: "GPU", egress: "", enforced: false },
          { id: "r3", name: "Sicher", egress: "network", enforced: true },
        ],
      },
    });
    renderWithProviders(<Egress me={testPrincipal("org_admin")} />, { route: "/egress", path: "/egress/*" });
    const status = await screen.findByTestId("egress-status");
    expect(status).toHaveTextContent("Auf dem Runner „Build host“ wird nichts erzwungen");
    expect(status).toHaveTextContent("Der Runner „GPU“ sagt nicht, ob er erzwingt");
    expect(status).not.toHaveTextContent("Sicher");
  });
});

const host = (id: string, pattern: string) => ({ id, pattern, note: "" });
const template = (extra = {}) => ({
  id: "t1", name: "Helpdesk", description: "", hosts: [host("h1", "help.example.org")], agents: [], created_at: "2026-01-01T00:00:00Z", ...extra,
});
const status = { enforced: true, open: false, defaults: [host("d1", "api.anthropic.com")], env: [], runners: [] };
const base = {
  "/api/v1/org/config-source": { managed: false, mine: false, key_gone: false },
  "/api/v1/egress/stats": { allowed_24h: 5, blocked_24h: 2, top_blocked: [{ host: "ads.example.net", count: 2 }] },
  "/api/v1/egress/templates": [template()],
  "/api/v1/egress/builtin": [],
  "/api/v1/egress/log": [],
  "/api/v1/agents": [{ id: "a1", slug: "ada", display_name: "Ada" }],
  "/api/v1/egress": status,
};
const show = (route: string, role = "org_admin") =>
  renderWithProviders(<Egress me={testPrincipal(role)} />, { route, path: "/egress/*" });

describe("The allowlist", () => {
  beforeEach(() => useGerman());

  it("opens the whole organisation's traffic only for the roles that answer for it", async () => {
    const { sent } = mockFetch({ ...base, "PATCH /api/v1/egress/open": {} });
    const first = show("/egress", "auditor");
    await screen.findByText("Ausgehender Verkehr dieser Organisation");
    expect(screen.queryByRole("button", { name: "Für alle Hosts öffnen" })).toBeNull();
    expect(screen.queryByPlaceholderText(/^host\.example\.com/)).toBeNull();
    first.unmount();
    show("/egress", "security");
    const card = (await screen.findByText("Ausgehender Verkehr dieser Organisation")).closest(".card") as HTMLElement;
    fireEvent.click(within(card).getByRole("button"));
    await waitFor(() => expect(sent).toEqual([{ method: "PATCH", path: "/egress/open", body: { open: true } }]));
  });

  it("adds a host to every agent's list and keeps what was typed when it is refused", async () => {
    let refused = true;
    const { sent } = mockFetch({
      ...base,
      "POST /api/v1/egress/defaults": () => (refused ? refuse(400, "* is not allowed as a host") : {}),
      "DELETE /api/v1/egress/defaults/d1": {},
    });
    show("/egress");
    const pattern = await screen.findByPlaceholderText(/^host\.example\.com/);
    fireEvent.change(pattern, { target: { value: " * " } });
    fireEvent.keyDown(pattern, { key: "Enter" });
    expect(await screen.findByText("* is not allowed as a host")).toBeInTheDocument();
    refused = false;
    fireEvent.change(pattern, { target: { value: "*.example.org" } });
    fireEvent.change(screen.getByPlaceholderText("Notiz (optional)"), { target: { value: "intranet" } });
    fireEvent.click(screen.getByRole("button", { name: "Hinzufügen" }));
    await waitFor(() => expect(pattern).toHaveValue(""));
    expect(sent.at(-1)?.body).toEqual({ pattern: "*.example.org", note: "intranet" });
    fireEvent.click(screen.getByRole("button", { name: "api.anthropic.com entfernen" }));
    await waitFor(() => expect(sent.at(-1)).toMatchObject({ method: "DELETE", path: "/egress/defaults/d1" }));
  });

  it("does not take a lookalike host for the model's endpoint", async () => {
    let defaults = [host("d1", "*.anthropic.com:443")];
    mockFetch({ ...base, "/api/v1/egress": () => ({ ...status, defaults }) });
    const first = show("/egress");
    await screen.findByText("*.anthropic.com:443");
    expect(screen.queryByText(/^Hinweis: Ohne den LLM-Endpunkt/)).toBeNull();
    first.unmount();
    defaults = [host("d1", "not-anthropic.com")];
    show("/egress");
    expect(await screen.findByText(/^Hinweis: Ohne den LLM-Endpunkt/)).toBeInTheDocument();
  });

  it("filters what was blocked, per agent", async () => {
    const { calls } = mockFetch({
      ...base,
      "/api/v1/egress/log": [
        { id: 1, created_at: "2026-01-02T10:00:00Z", agent_slug: "ada", host: "ads.example.net", method: "CONNECT", allowed: false },
        { id: 2, created_at: "2026-01-02T10:00:00Z", agent_slug: "ada", host: "help.example.org", method: "CONNECT", allowed: true },
      ],
    });
    show("/egress");
    expect(await screen.findByText(/2 Einträge, davon 1 blockiert/)).toBeInTheDocument();
    fireEvent.change(screen.getByLabelText("Nach Agent filtern"), { target: { value: "a1" } });
    fireEvent.click(screen.getByLabelText("nur blockierte"));
    await waitFor(() => expect(calls).toContain("GET /api/v1/egress/log?limit=100&agent=a1&blocked=true"));
  });

  it("creates a template and opens it", async () => {
    let templates = [template()];
    const { sent } = mockFetch({
      ...base,
      "/api/v1/egress/templates": () => templates,
      "POST /api/v1/egress/templates": () => {
        const made = template({ id: "t2", name: "Wiki", hosts: [] });
        templates = [template(), made];
        return made;
      },
    });
    show("/egress/templates");
    fireEvent.click(await screen.findByRole("button", { name: "Neues Template" }));
    const dialog = screen.getByRole("dialog");
    expect(within(dialog).getByRole("button", { name: "Anlegen" })).toBeDisabled();
    fireEvent.change(control("Name", dialog), { target: { value: " Wiki " } });
    fireEvent.click(within(dialog).getByRole("button", { name: "Anlegen" }));
    expect(await screen.findByRole("heading", { name: "Wiki" })).toBeInTheDocument();
    expect(sent[0].body).toEqual({ name: "Wiki", description: "" });
  });

  it("creates one template however often Enter is pressed, and can try again", async () => {
    let refused = true;
    const { sent } = mockFetch({ ...base, "POST /api/v1/egress/templates": () => (refused ? refuse(409, "name is taken") : template()) });
    show("/egress/templates");
    fireEvent.click(await screen.findByRole("button", { name: "Neues Template" }));
    const name = screen.getByPlaceholderText("Zammad-Prod");
    fireEvent.change(name, { target: { value: "Helpdesk" } });
    fireEvent.keyDown(name, { key: "Enter" });
    fireEvent.keyDown(name, { key: "Enter" });
    expect(await screen.findByText("name is taken")).toBeInTheDocument();
    expect(sent).toHaveLength(1);
    refused = false;
    fireEvent.keyDown(name, { key: "Enter" });
    fireEvent.keyDown(name, { key: "Enter" });
    await waitFor(() => expect(screen.queryByPlaceholderText("Zammad-Prod")).toBeNull());
    expect(sent).toHaveLength(2);
  });

  it("says before deleting a template which agents lose its hosts", async () => {
    let templates = [template({ agents: [{ id: "a1", slug: "ada", display_name: "Ada" }] })];
    const { sent } = mockFetch({
      ...base,
      "/api/v1/egress/templates": () => templates,
      "DELETE /api/v1/egress/templates/t1": () => {
        templates = [];
        return {};
      },
    });
    show("/egress/templates/t1");
    fireEvent.click(await screen.findByRole("button", { name: "Löschen" }));
    const dialog = screen.getByRole("dialog", { name: "Template „Helpdesk“ löschen?" });
    expect(dialog).toHaveTextContent("Das Template ist 1 Agenten zugewiesen — er verliert die zugehörigen Hosts");
    expect(sent).toEqual([]);
    fireEvent.click(within(dialog).getByRole("button", { name: "Löschen" }));
    expect(await screen.findByRole("button", { name: "Neues Template" })).toBeInTheDocument();
    expect(sent.map((s) => s.path)).toEqual(["/egress/templates/t1"]);
  });

  it("says beside the control why something stays as it is", async () => {
    mockFetch({
      ...base,
      "PATCH /api/v1/egress/open": refuse(403, "not for you"),
      "DELETE /api/v1/egress/defaults/d1": refuse(409, "the model needs it"),
      "DELETE /api/v1/egress/template-hosts/h1": refuse(409, "host is held"),
      "DELETE /api/v1/egress/templates/t1": refuse(409, "template is held"),
    });
    const first = show("/egress");
    const card = (await screen.findByText("Ausgehender Verkehr dieser Organisation")).closest(".card") as HTMLElement;
    fireEvent.click(within(card).getByRole("button"));
    expect(await within(card).findByRole("alert")).toHaveTextContent("not for you");
    fireEvent.click(screen.getByRole("button", { name: /^api\.anthropic\.com/ }));
    expect(await screen.findByText("the model needs it")).toBeInTheDocument();
    first.unmount();
    show("/egress/templates/t1");
    fireEvent.click(await screen.findByRole("button", { name: /^help\.example\.org/ }));
    expect(await screen.findByText("host is held")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Löschen" }));
    const dialog = screen.getByRole("dialog");
    fireEvent.click(within(dialog).getByRole("button", { name: "Löschen" }));
    expect(await within(dialog).findByRole("alert")).toHaveTextContent("template is held");
  });

  it("takes a template from the catalogue, and only once", async () => {
    let imported = false;
    const { sent } = mockFetch({
      ...base,
      "/api/v1/egress/builtin": () => [
        { slug: "pypi", name: "PyPI", description: "Python packages", hosts: [{ pattern: "pypi.org", note: "" }], imported, template_id: imported ? "t9" : undefined },
      ],
      "POST /api/v1/egress/builtin/pypi": () => {
        imported = true;
        return template({ id: "t9" });
      },
    });
    show("/egress/templates");
    fireEvent.click(await screen.findByRole("button", { name: "Übernehmen" }));
    expect(await screen.findByRole("link", { name: "übernommen" })).toHaveAttribute("href", "/egress/templates/t9");
    expect(screen.queryByRole("button", { name: "Übernehmen" })).toBeNull();
    expect(sent.map((s) => s.path)).toEqual(["/egress/builtin/pypi"]);
  });

  it("lets nobody edit a template that a repository holds", async () => {
    mockFetch({ ...base, "/api/v1/org/config-source": { managed: true, mine: false, key_gone: false } });
    show("/egress/templates/t1");
    await screen.findByText("help.example.org");
    await waitFor(() => expect(screen.queryByRole("button", { name: "Löschen" })).toBeNull());
    expect(screen.queryByRole("button", { name: "Hinzufügen" })).toBeNull();
  });

  it("says when the template is gone", async () => {
    mockFetch({ ...base, "/api/v1/egress/templates": [] });
    show("/egress/templates/t1");
    expect(await screen.findByText(/^Template nicht gefunden/)).toBeInTheDocument();
  });
});
