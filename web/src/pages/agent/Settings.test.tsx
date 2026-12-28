import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import { AgentSettings, AgentSettingsPane } from "./Settings";
import type { Agent } from "../../api";
import { mockFetch, refuse, renderWithProviders, useGerman } from "../../test/render";

beforeEach(() => useGerman());

const agent = (extra = {}) =>
  ({
    id: "a1", slug: "runa", display_name: "Runa", runtime: "claude-code", model: "", effort: "", max_turns: 0, budget_usd: 0, budget_period: "lifetime",
    sandbox_image: "", warm_sandbox: false, recording_level: "", runner_tags: ["gpu"], services: [], killed: false, job_title: "Bookkeeper",
    identities: {}, custom: {}, ...extra,
  }) as unknown as Agent;
const base = {
  "/api/v1/org/config-source": { managed: false, mine: false, key_gone: false },
  "/api/v1/org/profile-fields": [],
  "/api/v1/runtimes": [
    { name: "claude-code", capabilities: { effort_levels: ["low", "high"] } },
    { name: "gateway", capabilities: { models: ["m-1", "m-2"] } },
  ],
  "/api/v1/runtime-instances": [],
  "/api/v1/workplaces": [
    { name: "base", label: "base", description: "", default: true, image: "base:1", available: true },
    { name: "shop", label: "Shop", description: "Own tools", image: "shop:1", build: "make shop", available: false },
  ],
};
const pane = (a: Agent, editable = true) =>
  renderWithProviders(<AgentSettingsPane sub="allgemein" agent={a} editable={editable} canManage={editable} canSecrets={editable} isSecurity={false} />);
/** The control in the row a setting stands in. */
const field = (label: string) => {
  const row = screen.getAllByText(label, { selector: "span" })[0].parentElement!;
  return row.querySelector("input, select") as HTMLInputElement;
};
const settle = (el: HTMLInputElement, value: string) => {
  fireEvent.change(el, { target: { value } });
  fireEvent.blur(el);
};

describe("An agent's settings", () => {
  it("saves a field when it is left, and only if it changed", async () => {
    const ok = Object.fromEntries(["name", "slug", "max-turns", "runner-tags", "recording-retention"].map((p) => [`PATCH /api/v1/agents/a1/${p}`, {}]));
    const { sent } = mockFetch({ ...base, ...ok, "POST /api/v1/agents/a1/budget": {} });
    pane(agent());
    await screen.findByRole("option", { name: "low" });
    fireEvent.blur(field("Name"));
    settle(field("Name"), "   ");
    settle(field("Name"), " Ada ");
    settle(field("Max. Turns je Lauf"), "-3");
    settle(field("Max. Turns je Lauf"), "40");
    settle(field("Host-Anforderungen"), "gpu,");
    settle(field("Host-Anforderungen"), "gpu, arm64 ,");
    settle(field("Verlauf aufbewahren (Tage)"), "0");
    settle(field("Budget (USD)"), "12.5");
    await waitFor(() => expect(sent).toHaveLength(5));
    expect(sent.map((s) => [s.path.replace("/agents/a1/", ""), s.body])).toEqual([
      ["name", { display_name: "Ada" }],
      ["max-turns", { max_turns: 40 }],
      ["runner-tags", { runner_tags: ["gpu", "arm64"] }],
      // Nought days is an answer of its own, not "as the organisation".
      ["recording-retention", { retention_days: 0 }],
      ["budget", { budget_usd: 12.5, budget_period: "lifetime" }],
    ]);
  });

  it.each([
    ["Host-Anforderungen", "arm64", "runner-tags"],
    ["Verlauf aufbewahren (Tage)", "3", "recording-retention"],
    ["Max. Turns je Lauf", "40", "max-turns"],
  ])("says in the same card why %s stays as it is", async (label, value, path) => {
    mockFetch({ ...base, [`PATCH /api/v1/agents/a1/${path}`]: refuse(403, "not your agent") });
    pane(agent());
    settle(field(label), value);
    expect((await screen.findByRole("alert")).closest(".card")).toBe(field(label).closest(".card"));
    expect(screen.getByRole("alert")).toHaveTextContent("not your agent");
  });

  it("says why the sandbox is not kept warm and the workplace not changed", async () => {
    mockFetch({ ...base, "PATCH /api/v1/agents/a1/warm-sandbox": refuse(403, "may not warm"), "PATCH /api/v1/agents/a1/sandbox-image": refuse(400, "image is unknown") });
    pane(agent());
    await screen.findByRole("option", { name: /Shop/ });
    fireEvent.click(document.querySelector("input[type=checkbox]")!);
    expect(await screen.findByText("may not warm")).toBeInTheDocument();
    fireEvent.change(field("Arbeitsplatz"), { target: { value: "shop" } });
    expect(await screen.findByText("image is unknown")).toBeInTheDocument();
  });

  it("shows a slug that is taken beside the field", async () => {
    mockFetch({ ...base, "PATCH /api/v1/agents/a1/slug": refuse(409, "slug is taken") });
    pane(agent());
    settle(field("Slug"), "ada");
    expect((await screen.findAllByText(/slug is taken/))[0].parentElement!.parentElement).toContainElement(field("Slug"));
  });

  it("offers the models and levels the agent's seat serves before those of the engine", async () => {
    const { sent } = mockFetch({
      ...base,
      "/api/v1/runtime-instances": [{ id: "s1", engine: "gateway", models: ["seat-model"], effort_levels: ["deep"] }],
      "PATCH /api/v1/agents/a1/model": {},
      "PATCH /api/v1/agents/a1/runtime": { ok: true, warning: "claude is not installed here" },
    });
    pane(agent({ runtime: "gateway", runtime_id: "s1" }));
    await screen.findByRole("option", { name: "seat-model" });
    expect([...field("Modell").querySelectorAll("option")].map((o) => o.textContent)).toEqual(["Engine-Default (seat-model)", "seat-model"]);
    expect([...field("Denkaufwand").querySelectorAll("option")].map((o) => o.textContent)).toEqual(["leer = Engine-Default", "deep"]);
    fireEvent.change(field("Modell"), { target: { value: "seat-model" } });
    fireEvent.change(field("Engine"), { target: { value: "claude-code" } });
    expect(await screen.findByText("claude is not installed here")).toBeInTheDocument();
    expect(sent.map((s) => s.body)).toEqual([{ model: "seat-model" }, { runtime: "claude-code" }]);
  });

  it("warns of a workplace no host has, and keeps an image of the organisation's own", async () => {
    mockFetch(base);
    const { unmount } = pane(agent({ sandbox_image: "shop" }));
    expect(await screen.findByText(/Das Image shop:1 liegt auf keinem Runner/)).toHaveTextContent("make shop");
    unmount();
    pane(agent({ sandbox_image: "registry.example.org/own:2" }));
    await waitFor(() => expect(field("Arbeitsplatz")).toBeEnabled());
    expect(field("Arbeitsplatz")).toHaveValue("registry.example.org/own:2");
  });

  it("sends a service only once it has a name and an image", async () => {
    const { sent } = mockFetch({ ...base, "PATCH /api/v1/agents/a1/services": refuse(400, "image is not allowed") });
    pane(agent());
    fireEvent.click(await screen.findByRole("button", { name: "+ Dienst" }));
    settle(screen.getByPlaceholderText("db") as HTMLInputElement, "db");
    expect(sent).toEqual([]);
    settle(screen.getByPlaceholderText("postgres:16") as HTMLInputElement, "postgres:16");
    expect(await screen.findByText("image is not allowed")).toBeInTheDocument();
    settle(screen.getByPlaceholderText("KEY=value") as HTMLInputElement, "USER=ada, broken, URL=a=b");
    await waitFor(() => expect(sent).toHaveLength(2));
    expect(sent[1].body).toEqual({ services: [{ name: "db", image: "postgres:16", env: { USER: "ada", URL: "a=b" } }] });
  });

  it("deletes only after the second step", async () => {
    const { sent } = mockFetch({ ...base, "DELETE /api/v1/agents/a1": refuse(409, "a task is running") });
    pane(agent());
    fireEvent.click(await screen.findByRole("button", { name: "Agenten löschen" }));
    expect(screen.getByText("Runa unwiderruflich löschen?")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Abbrechen" }));
    fireEvent.click(screen.getByRole("button", { name: "Agenten löschen" }));
    expect(sent).toEqual([]);
    fireEvent.click(screen.getByRole("button", { name: "Ja, endgültig löschen" }));
    expect(await screen.findByText("a task is running")).toBeInTheDocument();
  });

  it("does not let the doctor be renamed", async () => {
    mockFetch(base);
    pane(agent({ slug: "covey-doctor" }));
    await screen.findByRole("option", { name: "low" });
    expect(field("Name")).toBeDisabled();
    expect(field("Slug")).toBeDisabled();
    expect(field("Max. Turns je Lauf")).toBeEnabled();
  });

  it("is locked where the configuration comes from a repository, but for what does not stand there", async () => {
    mockFetch({ ...base, "/api/v1/org/config-source": { managed: true, mine: false, key_gone: false } });
    pane(agent());
    await waitFor(() => expect(field("Name")).toBeDisabled());
    expect(field("Budget (USD)")).toBeDisabled();
    expect(field("Aufzeichnungstiefe")).toBeEnabled();
    expect(screen.getByRole("button", { name: "Agenten löschen" })).toBeInTheDocument();
  });

  it("is read by roles that may not change it, and a link to a closed area opens the first one", async () => {
    mockFetch(base);
    renderWithProviders(<AgentSettings agent={agent()} editable={false} canManage={false} canSecrets={false} isSecurity={false} />, { route: "/agents/a1?sub=secrets" });
    const tabs = within(screen.getAllByRole("tablist")[0]).getAllByRole("tab");
    expect(tabs.map((x) => x.textContent)).toEqual(["Allgemein", "Zeitplan", "Verhalten", "Internetzugriff", "Zugriff"]);
    expect(tabs[0]).toHaveAttribute("aria-selected", "true");
    expect(screen.getByText("Deine Rolle kann Einstellungen ansehen, aber nicht ändern.")).toBeInTheDocument();
    for (const l of ["Name", "Slug", "Engine", "Modell", "Budget (USD)", "Aufzeichnungstiefe"]) expect(field(l)).toBeDisabled();
    expect(screen.queryByRole("button", { name: "Agenten löschen" })).toBeNull();
  });
});
