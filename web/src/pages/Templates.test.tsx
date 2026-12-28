import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import Templates from "./Templates";
import { control, mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const template = (id: string, name: string, extra = {}) => ({
  id, org_id: "o1", name, description: "", builtin: false, created_at: "2026-03-02T10:00:00Z",
  bundle: { agent: { slug: "x", runtime: "claude-code" }, files: { "ZETA.md": "last", "ACCESS.md": "tickets", "SOUL.md": "You help." }, secrets: { org_keys: ["API_KEY"] } },
  ...extra,
});
const base = {
  "/api/v1/org/config-source": { managed: false, mine: false, key_gone: false },
  "/api/v1/templates": [template("t1", "Bücher Prüfer"), template("t2", "Support", { builtin: true })],
};
const card = async (name: string) => (await screen.findByText(name)).closest(".card") as HTMLElement;

describe("Templates", () => {
  it("creates an agent from a preview and says when the slug is taken", async () => {
    const { sent } = mockFetch({ ...base, "POST /api/v1/templates/t1/instantiate": refuse(409, "slug is taken") });
    renderWithProviders(<Templates me={testPrincipal("agent_owner")} />);
    fireEvent.click(within(await card("Bücher Prüfer")).getByRole("button", { name: "Vorschau" }));
    let dialog = screen.getByRole("dialog");
    // What the agent is comes first, whatever the order in the bundle.
    expect(within(dialog).getAllByRole("tab").map((x) => x.textContent)).toEqual(["SOUL.md", "ACCESS.md", "ZETA.md"]);
    expect(dialog).toHaveTextContent("You help.");
    expect(dialog).toHaveTextContent("Secrets: API_KEY");
    fireEvent.click(within(dialog).getByRole("tab", { name: "ACCESS.md" }));
    expect(dialog).toHaveTextContent("tickets");
    fireEvent.click(within(dialog).getByRole("button", { name: "Verwenden" }));
    dialog = screen.getByRole("dialog", { name: "Vorlage verwenden: Bücher Prüfer" });
    expect(control("Slug", dialog)).toHaveValue("buecher-pruefer");
    fireEvent.change(control("Anzeigename", dialog), { target: { value: "Ada " } });
    fireEvent.submit(control("Slug", dialog).form!);
    expect(await within(dialog).findByText("slug is taken")).toBeInTheDocument();
    expect(sent[0].body).toEqual({ slug: "buecher-pruefer", display_name: "Ada" });
  });

  it("deletes one's own after the question, and never one that came with covey", async () => {
    let list = base["/api/v1/templates"];
    const { sent } = mockFetch({
      ...base,
      "/api/v1/templates": () => list,
      "DELETE /api/v1/templates/t1": () => {
        list = list.slice(1);
        return {};
      },
    });
    const ask = vi.fn(() => false);
    vi.stubGlobal("confirm", ask);
    renderWithProviders(<Templates me={testPrincipal()} />);
    expect(within(await card("Support")).queryByRole("button", { name: "Löschen" })).toBeNull();
    const remove = within(await card("Bücher Prüfer")).getByRole("button", { name: "Löschen" });
    fireEvent.click(remove);
    expect(ask).toHaveBeenCalledWith("Vorlage „Bücher Prüfer“ löschen?");
    expect(sent).toEqual([]);
    ask.mockReturnValue(true);
    fireEvent.click(remove);
    await waitFor(() => expect(screen.queryByText("Bücher Prüfer")).toBeNull());
  });

  it("can only be looked at by an auditor", async () => {
    mockFetch(base);
    renderWithProviders(<Templates me={testPrincipal("auditor")} />);
    const c = await card("Bücher Prüfer");
    expect(within(c).getAllByRole("button").map((b) => b.textContent)).toEqual(["Vorschau"]);
    fireEvent.click(within(c).getByRole("button"));
    expect(within(screen.getByRole("dialog")).queryByRole("button", { name: "Verwenden" })).toBeNull();
  });

  it("says that the list could not be loaded", async () => {
    mockFetch({ ...base, "/api/v1/templates": refuse(500, "x") });
    renderWithProviders(<Templates me={testPrincipal()} />);
    expect(await screen.findByText("Fehler beim Laden.")).toBeInTheDocument();
    expect(screen.queryByText("Noch keine Vorlagen vorhanden.")).toBeNull();
  });
});
