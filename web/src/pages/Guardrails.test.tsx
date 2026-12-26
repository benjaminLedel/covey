import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import Guardrails from "./Guardrails";
import { control, mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const rule = (extra = {}) => ({
  id: "g1", scope_level: "global", rule_type: "require_approval", pattern: "jira:comment", params: {}, enabled: true,
  created_at: "2026-01-01T00:00:00Z", ...extra,
});
const base = {
  "/api/v1/org/config-source": { managed: false, mine: false, key_gone: false },
  "/api/v1/guardrails/events": [],
  "/api/v1/agents": [{ id: "a1", slug: "ada", display_name: "Ada" }],
  "/api/v1/guardrails": [rule()],
};
const card = async (text: string) => (await screen.findByText(text, { selector: ".card > .mono" })).closest(".card") as HTMLElement;

describe("Guard rails", () => {
  it("does not claim that there are no rules when they could not be loaded", async () => {
    mockFetch({ ...base, "/api/v1/guardrails/events": refuse(500, "log away"), "/api/v1/guardrails": refuse(500, "database away") });
    const { unmount } = renderWithProviders(<Guardrails me={testPrincipal()} />);
    expect(await screen.findByText("Die Regeln konnten nicht geladen werden: database away")).toBeInTheDocument();
    expect(await screen.findByText("Die letzten Treffer konnten nicht geladen werden: log away")).toBeInTheDocument();
    expect(screen.queryByText(/^Keine Regeln definiert/)).toBeNull();
    unmount();
    mockFetch({ ...base, "/api/v1/guardrails": null });
    renderWithProviders(<Guardrails me={testPrincipal()} />);
    expect(await screen.findByText(/^Keine Regeln definiert/)).toBeInTheDocument();
  });

  it("creates an approval rule for one agent, and shows why the server refuses one", async () => {
    const { sent } = mockFetch({ ...base, "POST /api/v1/guardrails": refuse(400, "pattern is not valid") });
    renderWithProviders(<Guardrails me={testPrincipal()} />);
    await screen.findByRole("option", { name: "nur Ada" });
    fireEvent.click(screen.getByRole("button", { name: "covey:*" }));
    fireEvent.change(control("Gilt für"), { target: { value: "a1" } });
    fireEvent.click(screen.getByRole("button", { name: "Regel anlegen" }));
    expect(await screen.findByText("pattern is not valid")).toBeInTheDocument();
    expect(control("Muster")).toHaveValue("covey:*");
    expect(sent[0].body).toEqual({ rule_type: "require_approval", pattern: "covey:*", scope_level: "agent", agent_id: "a1" });
  });

  it("sends a monthly budget as a number for everything", async () => {
    const { sent } = mockFetch({ ...base, "POST /api/v1/guardrails": rule() });
    renderWithProviders(<Guardrails me={testPrincipal("security")} />);
    await card("jira:comment");
    fireEvent.change(control("Regeltyp"), { target: { value: "budget_limit" } });
    expect(screen.getByText(/^Überschreitet der Agent den Kosten-Deckel/)).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Regel anlegen" }));
    expect(sent).toEqual([]);
    fireEvent.change(control("Deckel (USD)"), { target: { value: "25.5" } });
    fireEvent.change(control("Zeitraum"), { target: { value: "month" } });
    fireEvent.click(screen.getByRole("button", { name: "Regel anlegen" }));
    await waitFor(() => expect(sent).toHaveLength(1));
    expect(sent[0].body).toEqual({ rule_type: "budget_limit", pattern: "*", scope_level: "global", params: { usd: 25.5, period: "month" } });
  });

  it("sends what a style gate does with a finding", async () => {
    const { sent } = mockFetch({ ...base, "POST /api/v1/guardrails": rule() });
    renderWithProviders(<Guardrails me={testPrincipal()} />);
    await card("jira:comment");
    fireEvent.change(control("Regeltyp"), { target: { value: "style_gate" } });
    fireEvent.change(control("Muster"), { target: { value: "mail:*" } });
    fireEvent.change(control("Bei Befunden"), { target: { value: "deny" } });
    fireEvent.change(control("Mind. Wörter"), { target: { value: "" } });
    fireEvent.click(screen.getByRole("button", { name: "Regel anlegen" }));
    await waitFor(() => expect(sent).toHaveLength(1));
    expect(sent[0].body).toMatchObject({ params: { mode: "deny", min_words: 60 } });
  });

  it("pauses and removes a rule", async () => {
    let rules = [rule()];
    const { sent } = mockFetch({
      ...base,
      "/api/v1/guardrails": () => rules,
      "PATCH /api/v1/guardrails/g1": () => {
        rules = [rule({ enabled: false })];
        return {};
      },
      "DELETE /api/v1/guardrails/g1": () => {
        rules = [];
        return {};
      },
    });
    renderWithProviders(<Guardrails me={testPrincipal()} />);
    fireEvent.click(within(await card("jira:comment")).getByRole("button", { name: "Pausieren" }));
    expect(await screen.findByText("pausiert")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Entfernen" }));
    expect(await screen.findByText(/^Keine Regeln definiert/)).toBeInTheDocument();
    expect(sent.map((s) => [s.method, s.path, s.body])).toEqual([
      ["PATCH", "/guardrails/g1", { enabled: false }],
      ["DELETE", "/guardrails/g1", undefined],
    ]);
  });

  it("says in the rule's own card why it stays, and why a test gave nothing", async () => {
    mockFetch({
      ...base,
      "/api/v1/guardrails": [rule(), rule({ id: "g2", pattern: "mail:send" })],
      "PATCH /api/v1/guardrails/g2": refuse(403, "may not pause"),
      "DELETE /api/v1/guardrails/g2": refuse(403, "may not remove"),
      "POST /api/v1/guardrails/test": refuse(400, "no such action"),
    });
    renderWithProviders(<Guardrails me={testPrincipal()} />);
    const mail = await card("mail:send");
    fireEvent.click(within(mail).getByRole("button", { name: "Pausieren" }));
    expect(await within(mail).findByRole("alert")).toHaveTextContent("may not pause");
    fireEvent.click(within(mail).getByRole("button", { name: "Entfernen" }));
    await waitFor(() => expect(screen.getByRole("alert")).toHaveTextContent("may not remove"));
    fireEvent.change(control("System oder Aktion"), { target: { value: "nothing" } });
    fireEvent.click(screen.getByRole("button", { name: "Testen" }));
    expect(await screen.findByText("no such action")).toBeInTheDocument();
  });

  it("leaves the rules readable but unchangeable for other roles and when a repository holds them", async () => {
    let managed = false;
    mockFetch({ ...base, "/api/v1/org/config-source": () => ({ ...base["/api/v1/org/config-source"], managed }) });
    const first = renderWithProviders(<Guardrails me={testPrincipal("auditor")} />);
    expect(within(await card("jira:comment")).queryByRole("button")).toBeNull();
    expect(screen.queryByRole("button", { name: "Regel anlegen" })).toBeNull();
    first.unmount();
    managed = true;
    renderWithProviders(<Guardrails me={testPrincipal()} />);
    const shown = await card("jira:comment");
    await waitFor(() => expect(within(shown).queryByRole("button")).toBeNull());
    expect(screen.queryByRole("button", { name: "Regel anlegen" })).toBeNull();
  });

  it("tests an action against the rules and names the one that decides", async () => {
    const { sent } = mockFetch({
      ...base,
      "POST /api/v1/guardrails/test": { subject: "jira:comment", decision: "require_approval", rule: rule(), budget_limit_usd: 5 },
    });
    renderWithProviders(<Guardrails me={testPrincipal("auditor")} />);
    await screen.findByRole("option", { name: "Ada" });
    fireEvent.change(control("System oder Aktion"), { target: { value: "jira:comment" } });
    fireEvent.change(control("Als Agent"), { target: { value: "a1" } });
    fireEvent.click(screen.getByRole("button", { name: "Testen" }));
    expect(await screen.findByText("Freigabe nötig")).toBeInTheDocument();
    expect(screen.getByText("ausgelöst durch Freigabe-Pflicht jira:comment (global)")).toBeInTheDocument();
    expect(screen.getByText("Budget-Deckel: 5.00 USD")).toBeInTheDocument();
    expect(sent[0].body).toEqual({ subject: "jira:comment", agent_id: "a1" });
  });

  it("lists which agent ran into which rule", async () => {
    mockFetch({
      ...base,
      "/api/v1/guardrails/events": [{ id: 1, agent_id: "a1", created_at: "2026-01-02T10:00:00Z", payload: { rule: "deny_action", action: "mail:send" } }],
    });
    renderWithProviders(<Guardrails me={testPrincipal()} />);
    const hit = (await screen.findByText("mail:send")).closest(".card")!;
    expect(hit).toHaveTextContent("deny_action");
    await waitFor(() => expect(hit).toHaveTextContent("Ada"));
  });
});
