import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import Skills from "./Skills";
import { control, mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const skill = (extra = {}) => ({
  id: "s1", org_id: "o1", name: "refunds", description: "Use when a refund is asked for.", assigned_to: ["a1"], updated_at: "2026-01-01T00:00:00Z", ...extra,
});
const base = {
  "/api/v1/org/config-source": { managed: false, mine: false, key_gone: false },
  "/api/v1/skills": [skill()],
  "/api/v1/agents": [
    { id: "a1", slug: "ada", display_name: "Ada" },
    { id: "a2", slug: "grace", display_name: "Grace" },
  ],
};
const card = async () => (await screen.findByText("refunds")).closest(".card") as HTMLElement;

describe("Skill library", () => {
  it("links a skill to an agent and unlinks it, and says when the server refuses", async () => {
    const { sent } = mockFetch({
      ...base,
      "PUT /api/v1/skills/s1/agents/a2": refuse(409, "Grace has a skill of that name"),
      "DELETE /api/v1/skills/s1/agents/a1": {},
    });
    renderWithProviders(<Skills me={testPrincipal()} />);
    const c = await card();
    await within(c).findByRole("option", { name: "Grace" });
    expect(within(c).queryByRole("option", { name: "Ada" })).toBeNull();
    fireEvent.change(within(c).getByRole("combobox"), { target: { value: "a2" } });
    expect(await screen.findByText("Grace has a skill of that name")).toBeInTheDocument();
    fireEvent.click(within(c).getByTitle("Verlinkung lösen"));
    await waitFor(() => expect(sent.map((s) => `${s.method} ${s.path}`)).toEqual(["PUT /skills/s1/agents/a2", "DELETE /skills/s1/agents/a1"]));
  });

  it("deletes only after the question", async () => {
    const { sent } = mockFetch({ ...base, "DELETE /api/v1/skills/s1": {} });
    const ask = vi.fn(() => false);
    vi.stubGlobal("confirm", ask);
    renderWithProviders(<Skills me={testPrincipal()} />);
    const remove = within(await card()).getByRole("button", { name: "Löschen" });
    fireEvent.click(remove);
    expect(ask).toHaveBeenCalledWith(expect.stringContaining("Skill refunds löschen?"));
    expect(sent).toEqual([]);
    ask.mockReturnValue(true);
    fireEvent.click(remove);
    await waitFor(() => expect(sent).toHaveLength(1));
  });

  it("creates a skill with a second file, and SKILL.md cannot be removed", async () => {
    const { sent } = mockFetch({ ...base, "POST /api/v1/skills": refuse(409, "name is taken") });
    renderWithProviders(<Skills me={testPrincipal("agent_owner")} />);
    await card();
    fireEvent.click(screen.getByRole("button", { name: "Neuer Skill" }));
    const dialog = screen.getByRole("dialog");
    const save = within(dialog).getByRole("button", { name: "Speichern" });
    fireEvent.change(control("Name", dialog), { target: { value: "returns " } });
    expect(save).toBeDisabled();
    fireEvent.change(control("Beschreibung", dialog), { target: { value: "Use when goods come back." } });
    fireEvent.change(control("Weitere Angaben", dialog), { target: { value: "author: ada\nno separator\nurl: https://example.org" } });
    expect(within(dialog).queryByRole("button", { name: "Entfernen" })).toBeNull();
    const path = control("Datei hinzufügen", dialog);
    for (const name of ["ref.md", "ref.md"]) {
      fireEvent.change(path, { target: { value: name } });
      fireEvent.keyDown(path, { key: "Enter" });
    }
    fireEvent.change(control("ref.md", dialog), { target: { value: "Goods come back within 14 days." } });
    fireEvent.click(save);
    expect(await within(dialog).findByText("name is taken")).toBeInTheDocument();
    expect(sent[0].body).toEqual({
      name: "returns", description: "Use when goods come back.", license: "", compatibility: "", allowed_tools: "",
      metadata: { author: "ada", url: "https://example.org" },
      files: [{ path: "SKILL.md", content: "" }, { path: "ref.md", content: "Goods come back within 14 days." }],
    });
  });

  it("edits the state the server holds now, keeps files it cannot show and locks the name", async () => {
    const image = { path: "logo.png", content: "AAAA", encoding: "base64" };
    const { sent } = mockFetch({
      ...base,
      "/api/v1/skills/s1": skill({ description: "Changed meanwhile.", files: [{ path: "SKILL.md", content: "Do it." }, image] }),
      "PUT /api/v1/skills/s1": skill(),
    });
    renderWithProviders(<Skills me={testPrincipal()} />);
    fireEvent.click(within(await card()).getByRole("button", { name: "Bearbeiten" }));
    const dialog = await screen.findByRole("dialog");
    expect(control("Name", dialog)).toBeDisabled();
    expect(control("Beschreibung", dialog)).toHaveValue("Changed meanwhile.");
    expect(dialog).toHaveTextContent("nicht bearbeiten lässt (Bild, Vorlage) · 3 B");
    fireEvent.change(control("SKILL.md", dialog), { target: { value: "Do it twice." } });
    fireEvent.click(within(dialog).getByRole("button", { name: "Speichern" }));
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
    expect(sent[0].body).toMatchObject({ files: [{ path: "SKILL.md", content: "Do it twice." }, image] });
  });

  it("only shows the library to roles that may not change it", async () => {
    mockFetch({ ...base, "/api/v1/skills": [skill({ assigned_to: [] })] });
    renderWithProviders(<Skills me={testPrincipal("auditor")} />);
    const c = await card();
    expect(c).toHaveTextContent("niemandem — wirkt nirgends");
    expect(within(c).queryByRole("button")).toBeNull();
    expect(screen.queryByRole("button", { name: "Neuer Skill" })).toBeNull();
  });
});

describe("Importing skills", () => {
  const item = (name: string, extra = {}) => ({ dir: name, name, description: "", files: 1, exists: false, problems: [], ...extra });

  it("looks first, then imports only what is ticked and has no fault", async () => {
    const { sent } = mockFetch({ ...base });
    const answers = [
      { dry_run: true, imported: 0, skills: [item("pdf"), item("csv", { exists: true }), item("bad", { problems: ["SKILL.md is missing"] })] },
      { dry_run: false, imported: 1, skills: [] },
    ];
    const inner = globalThis.fetch;
    vi.stubGlobal("fetch", async (url: string, init?: RequestInit) => {
      const res = await inner(url, init);
      return String(url).endsWith("/skills/import") ? Response.json(answers.shift()) : res;
    });
    renderWithProviders(<Skills me={testPrincipal()} />);
    await card();
    fireEvent.click(screen.getByRole("button", { name: "Importieren" }));
    const dialog = screen.getByRole("dialog");
    expect(within(dialog).getByRole("button", { name: "Prüfen" })).toBeDisabled();
    fireEvent.change(within(dialog).getByPlaceholderText(/github\.com/), { target: { value: " https://git.example.org/skills " } });
    fireEvent.click(within(dialog).getByRole("button", { name: "Prüfen" }));
    expect(await within(dialog).findByText("SKILL.md is missing")).toBeInTheDocument();
    const box = (name: string) => within(within(dialog).getByText(name).closest(".card") as HTMLElement).getByRole("checkbox");
    expect(box("bad")).toBeDisabled();
    fireEvent.click(box("csv"));
    fireEvent.click(within(dialog).getByRole("button", { name: "1 Skill importieren" }));
    expect(await within(dialog).findByText("1 Skill importiert.")).toBeInTheDocument();
    expect(sent.map((s) => s.body)).toEqual([
      { url: "https://git.example.org/skills", dry_run: true, replace: false },
      { url: "https://git.example.org/skills", dry_run: false, replace: false, names: ["pdf"] },
    ]);
  });

  it("forgets the check when the source changes, and shows why one failed", async () => {
    let fails = false;
    mockFetch({
      ...base,
      "POST /api/v1/skills/import": () => (fails ? refuse(502, "repository does not answer") : { dry_run: true, imported: 0, skills: [item("pdf")] }),
    });
    renderWithProviders(<Skills me={testPrincipal()} />);
    await card();
    fireEvent.click(screen.getByRole("button", { name: "Importieren" }));
    const dialog = screen.getByRole("dialog");
    const url = within(dialog).getByPlaceholderText(/github\.com/);
    fireEvent.change(url, { target: { value: "https://git.example.org/a" } });
    fireEvent.click(within(dialog).getByRole("button", { name: "Prüfen" }));
    await within(dialog).findByText("pdf");
    fireEvent.click(within(dialog).getByLabelText("Gleichnamige Skills ersetzen"));
    expect(within(dialog).queryByText("pdf")).toBeNull();
    fails = true;
    fireEvent.click(within(dialog).getByRole("button", { name: "Prüfen" }));
    expect(await within(dialog).findByText("repository does not answer")).toBeInTheDocument();
  });
});
