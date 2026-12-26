import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import Targets from "./Targets";
import { control, mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const plugin = (name: string, label: string, extra = {}) => ({
  name, label, description: `${label} for tests`, kind: "builtin", category: "other", enabled: false, ...extra,
});
const jira = plugin("jira", "Jira", { category: "ticketing", enabled: true });
const files = plugin("shelf", "Shelf", { category: "files" });
const own = plugin("helpdesk", "Helpdesk", { kind: "custom", category: "something-new" });
const weather = plugin("weather", "Weather", { kind: "mcp", enabled: true, manifest: { url: "https://mcp.example.org/mcp", tools: [{ name: "forecast", description: "Tomorrow\nand after" }] } });
const base = {
  "/api/v1/org/config-source": { managed: false, mine: false, key_gone: false },
  "/api/v1/targets": [files, jira, own, weather],
};
const names = () => [...document.querySelectorAll(".tgt-card .tgt-name")].map((n) => n.textContent);
const cardOf = async (label: string) => (await screen.findByText(label, { selector: ".tgt-name" })).closest("article") as HTMLElement;
const details = async (label: string) => {
  fireEvent.click(within(await cardOf(label)).getByRole("button", { name: "Details" }));
  return screen.getByRole("dialog", { name: label });
};

describe("Connections", () => {
  it("puts what is active first, and finds by category and by word", async () => {
    mockFetch(base);
    renderWithProviders(<Targets me={testPrincipal()} />);
    await cardOf("Jira");
    expect(names()).toEqual(["Jira", "Weather", "Helpdesk", "Shelf"]);
    // A category nobody knows counts as "other" instead of disappearing.
    fireEvent.click(screen.getByRole("button", { name: "Sonstige 2" }));
    expect(names()).toEqual(["Weather", "Helpdesk"]);
    fireEvent.click(screen.getByRole("button", { name: "Alle 4" }));
    fireEvent.change(screen.getByRole("searchbox"), { target: { value: "SHELF for" } });
    expect(names()).toEqual(["Shelf"]);
    fireEvent.change(screen.getByRole("searchbox"), { target: { value: "nothing" } });
    expect(screen.getByText("Kein Zielsystem passt zu Suche und Filter.")).toBeInTheDocument();
  });

  it("switches one off from its details", async () => {
    let enabled = true;
    const { sent } = mockFetch({
      ...base,
      "/api/v1/targets": () => [{ ...jira, enabled }],
      "PATCH /api/v1/targets/jira": () => {
        enabled = false;
        return {};
      },
    });
    renderWithProviders(<Targets me={testPrincipal("security")} />);
    const dialog = await details("Jira");
    // Shipped with the server: it can be switched off, not removed.
    expect(within(dialog).queryByRole("button", { name: "Löschen" })).toBeNull();
    fireEvent.click(within(dialog).getByRole("button", { name: "Deaktivieren" }));
    expect(await within(dialog).findByRole("button", { name: "Aktivieren" })).toBeInTheDocument();
    expect(sent).toEqual([{ method: "PATCH", path: "/targets/jira", body: { enabled: false } }]);
  });

  it("deletes a plugin of one's own only after the question that names it", async () => {
    let list = [jira, own];
    const { sent } = mockFetch({
      ...base,
      "/api/v1/targets": () => list,
      "DELETE /api/v1/targets/helpdesk": () => {
        list = [jira];
        return {};
      },
    });
    renderWithProviders(<Targets me={testPrincipal()} />);
    fireEvent.click(within(await details("Helpdesk")).getByRole("button", { name: "Löschen" }));
    const ask = screen.getByRole("dialog", { name: "Löschen" });
    expect(ask).toHaveTextContent("Plugin „helpdesk“ wirklich löschen?");
    expect(sent).toEqual([]);
    fireEvent.click(within(ask).getByRole("button", { name: "Löschen" }));
    await waitFor(() => expect(names()).toEqual(["Jira"]));
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("says in the open dialog why a plugin stays as it is", async () => {
    mockFetch({
      ...base,
      "PATCH /api/v1/targets/weather": refuse(403, "may not switch"),
      "POST /api/v1/targets/weather/discover": refuse(502, "server is silent"),
      "DELETE /api/v1/targets/helpdesk": refuse(409, "an agent uses it"),
    });
    renderWithProviders(<Targets me={testPrincipal()} />);
    const weather_ = await details("Weather");
    fireEvent.click(within(weather_).getByRole("button", { name: "Tools aktualisieren" }));
    expect(await within(weather_).findByText("server is silent")).toBeInTheDocument();
    fireEvent.click(within(weather_).getByRole("button", { name: "Deaktivieren" }));
    expect(await within(weather_).findByText("may not switch")).toBeInTheDocument();
    fireEvent.click(within(weather_).getAllByRole("button", { name: "Schließen" })[0]);
    const helpdesk = await details("Helpdesk");
    // What another plugin was refused does not stand here.
    expect(within(helpdesk).queryByRole("alert")).toBeNull();
    fireEvent.click(within(helpdesk).getByRole("button", { name: "Löschen" }));
    const ask = screen.getByRole("dialog", { name: "Löschen" });
    fireEvent.click(within(ask).getByRole("button", { name: "Löschen" }));
    expect(await within(ask).findByRole("alert")).toHaveTextContent("an agent uses it");
  });

  it("asks an MCP server again with a token that is not kept", async () => {
    const { sent } = mockFetch({ ...base, "POST /api/v1/targets/weather/discover": {} });
    renderWithProviders(<Targets me={testPrincipal()} />);
    const dialog = await details("Weather");
    expect(within(dialog).getByText("forecast").closest("li")).toHaveTextContent("forecast — Tomorrow");
    const token = within(dialog).getByPlaceholderText("Token (falls Auth nötig)");
    expect(token).toHaveAttribute("type", "password");
    fireEvent.change(token, { target: { value: "t0k3n" } });
    fireEvent.click(within(dialog).getByRole("button", { name: "Tools aktualisieren" }));
    await waitFor(() => expect(sent).toEqual([{ method: "POST", path: "/targets/weather/discover", body: { token: "t0k3n" } }]));
  });

  it("keeps a manifest in the form when the server finds a fault in it", async () => {
    let fault = true;
    const { sent } = mockFetch({ ...base, "POST /api/v1/targets": () => (fault ? refuse(400, "actions.comment: path is missing") : {}) });
    renderWithProviders(<Targets me={testPrincipal()} />);
    await cardOf("Jira");
    fireEvent.click(screen.getByRole("button", { name: "Manifest hochladen…" }));
    const dialog = screen.getByRole("dialog");
    const upload = within(dialog).getByRole("button", { name: "Hochladen" });
    expect(upload).toBeDisabled();
    fireEvent.change(within(dialog).getByRole("textbox"), { target: { value: '{"name":"helpdesk"}' } });
    fireEvent.click(upload);
    expect(await within(dialog).findByText("actions.comment: path is missing")).toBeInTheDocument();
    expect(within(dialog).getByRole("textbox")).toHaveValue('{"name":"helpdesk"}');
    fault = false;
    fireEvent.click(upload);
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
    expect(sent[0].body).toEqual({ name: "helpdesk" });
  });

  it("connects an MCP server and says when it was created but did not answer", async () => {
    const { sent } = mockFetch({ ...base, "POST /api/v1/targets/mcp": { name: "maps", discover_error: "401 unauthorized" } });
    renderWithProviders(<Targets me={testPrincipal()} />);
    await cardOf("Jira");
    fireEvent.click(screen.getByRole("button", { name: "MCP-Server hinzufügen…" }));
    const dialog = screen.getByRole("dialog");
    fireEvent.change(control("Name (Slug)", dialog), { target: { value: " maps " } });
    expect(within(dialog).getByRole("button", { name: "Anbinden & Tools entdecken" })).toBeDisabled();
    fireEvent.change(control("Endpoint-URL", dialog), { target: { value: "https://maps.example.org/mcp" } });
    fireEvent.change(control("Auth-Header", dialog), { target: { value: "Authorization" } });
    fireEvent.click(within(dialog).getByRole("button", { name: "Anbinden & Tools entdecken" }));
    expect(await within(dialog).findByText("Angelegt, aber Tool-Discovery fehlgeschlagen: 401 unauthorized")).toBeInTheDocument();
    expect(sent[0].body).toEqual({
      name: "maps", label: "", description: "", url: "https://maps.example.org/mcp", auth: { header: "Authorization", format: "" }, token: "",
    });
  });

  it("lets other roles look, but not set up, switch or connect", async () => {
    mockFetch(base);
    renderWithProviders(<Targets me={testPrincipal("agent_owner")} />);
    const dialog = await details("Weather");
    expect(within(dialog).getAllByRole("button").map((b) => b.textContent || b.getAttribute("aria-label"))).toEqual(["Schließen", "Schließen"]);
    expect(screen.queryByRole("button", { name: "Einrichten" })).toBeNull();
    expect(screen.queryByRole("button", { name: "Manifest hochladen…" })).toBeNull();
    expect(screen.getByText(/kann Zielsysteme ansehen, aber nicht verwalten/)).toBeInTheDocument();
  });

  it("shows no catalogue in a personal workspace", async () => {
    mockFetch(base);
    renderWithProviders(<Targets me={{ ...testPrincipal(), Personal: true }} />);
    await cardOf("Jira");
    expect(screen.getAllByRole("tab").map((x) => x.textContent)).toEqual(["Vorhanden", "Aktiv (2)"]);
  });
});
