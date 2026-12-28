import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import { GuidedCreate } from "./GuidedCreate";
import { control, mockFetch, refuse, renderWithProviders, useGerman } from "../../test/render";

beforeEach(() => useGerman());

const created = { id: "a1", slug: "runa", display_name: "Runa" };
const base = {
  "/api/v1/runtimes": [{ name: "claude-code" }, { name: "gateway" }],
  "/api/v1/targets": [
    { name: "jira", label: "Jira", enabled: true, scopes: ["read", "comment", "write"] },
    { name: "shelf", label: "Shelf", enabled: false, scopes: ["read"] },
  ],
  "/api/v1/org/chart": { humans: [{ id: "h1", display_name: "Ada" }], departments: [{ id: "d1", name: "Accounts" }], agents: [] },
  "POST /api/v1/agents": created,
};
const show = () => {
  const onDone = vi.fn();
  const onBack = vi.fn();
  renderWithProviders(<GuidedCreate onBack={onBack} onDone={onDone} />);
  return { onDone, onBack };
};
const next = () => fireEvent.click(screen.getByRole("button", { name: "Weiter" }));
const toLast = () => fireEvent.click(screen.getByText("Zuständig", { selector: "li" }));

describe("Creating an agent step by step", () => {
  it("writes the answers into the files the platform reads", async () => {
    const { sent } = mockFetch({
      ...base, "PUT /api/v1/agents/a1/config": {}, "PATCH /api/v1/agents/a1/supervisor": { ok: true }, "PATCH /api/v1/agents/a1/department": { ok: true },
    });
    const { onDone } = show();
    expect(screen.getByRole("button", { name: "Weiter" })).toBeDisabled();
    fireEvent.change(control("Anzeigename"), { target: { value: "Runa Größe" } });
    expect(control("Slug")).toHaveValue("runa-groesse");
    await screen.findByRole("option", { name: "gateway" });
    fireEvent.change(control("Engine"), { target: { value: "gateway" } });
    next();
    fireEvent.change(control("Was ist sein Auftrag?"), { target: { value: " You answer invoices. " } });
    fireEvent.change(control("Wofür ist er zuständig"), { target: { value: "No contracts." } });
    next();
    // Only what the organisation has switched on can be handed out.
    expect(screen.queryByLabelText("Shelf")).toBeNull();
    fireEvent.click(await screen.findByLabelText("Jira"));
    fireEvent.click(screen.getByLabelText("comment"));
    fireEvent.click(screen.getByLabelText("write"));
    next();
    fireEvent.change(control("Vorgesetzt"), { target: { value: "h1" } });
    fireEvent.change(control("Abteilung"), { target: { value: "d1" } });
    expect(sent).toEqual([]);
    fireEvent.click(screen.getByRole("button", { name: "Agent anlegen" }));
    await waitFor(() => expect(onDone).toHaveBeenCalled());
    expect(onDone.mock.calls[0][0]).toEqual(created);
    expect(sent).toEqual([
      { method: "POST", path: "/agents", body: { slug: "runa-groesse", display_name: "Runa Größe", runtime: "gateway" } },
      {
        method: "PUT", path: "/agents/a1/config",
        body: {
          files: {
            "SOUL.md": "# Runa Größe\n\n## Rolle\nYou answer invoices.\n",
            "CAPABILITIES.md": "# Zuständigkeit\n\nNo contracts.\n",
            "ACCESS.md": "- system: jira scope: read,write\n",
            "ORG.md": "# Organisation\n\nVorgesetzt: Ada. Dorthin eskalieren.\n",
          },
        },
      },
      { method: "PATCH", path: "/agents/a1/supervisor", body: { supervisor_id: "h1" } },
      { method: "PATCH", path: "/agents/a1/department", body: { department_id: "d1" } },
    ]);
  });

  it("writes down a system that knows no scopes, and takes one off with its last scope", async () => {
    const { sent } = mockFetch({
      ...base, "PUT /api/v1/agents/a1/config": {},
      "/api/v1/targets": [{ name: "weather", label: "Weather", enabled: true }, { name: "jira", label: "Jira", enabled: true, scopes: ["read"] }],
    });
    const { onDone } = show();
    fireEvent.change(control("Anzeigename"), { target: { value: "Runa" } });
    fireEvent.click(screen.getByText("Darf", { selector: "li" }));
    fireEvent.click(await screen.findByLabelText("Weather"));
    fireEvent.click(screen.getByLabelText("Jira"));
    fireEvent.click(screen.getByLabelText("read"));
    // A line without a scope would allow everything: nobody asked for that.
    expect(screen.getByLabelText("Jira")).not.toBeChecked();
    toLast();
    fireEvent.click(screen.getByRole("button", { name: "Agent anlegen" }));
    await waitFor(() => expect(onDone).toHaveBeenCalled());
    expect(sent[1].body).toEqual({ files: { "ACCESS.md": "- system: weather\n" } });
  });

  it("goes on with the agent it has created when a later step failed", async () => {
    let refused = true;
    const { sent } = mockFetch({
      ...base, "PATCH /api/v1/agents/a1/slug": {}, "PATCH /api/v1/agents/a1/name": {},
      "PATCH /api/v1/agents/a1/department": () => (refused ? refuse(500, "try again later") : { ok: true }),
    });
    const { onDone } = show();
    fireEvent.change(control("Anzeigename"), { target: { value: "Runa" } });
    toLast();
    await screen.findByRole("option", { name: "Accounts" });
    fireEvent.change(control("Abteilung"), { target: { value: "d1" } });
    fireEvent.click(screen.getByRole("button", { name: "Agent anlegen" }));
    expect(await screen.findByText("try again later")).toBeInTheDocument();
    refused = false;
    // What is corrected in between reaches the agent that exists.
    fireEvent.click(screen.getByText("Wer", { selector: "li" }));
    fireEvent.change(control("Anzeigename"), { target: { value: "Bela" } });
    toLast();
    fireEvent.click(screen.getByRole("button", { name: "Agent anlegen" }));
    await waitFor(() => expect(onDone).toHaveBeenCalled());
    expect(onDone.mock.calls[0][0]).toMatchObject({ id: "a1", slug: "bela", display_name: "Bela" });
    expect(sent.map((s) => `${s.method} ${s.path}`)).toEqual([
      "POST /agents", "PATCH /agents/a1/department",
      "PATCH /agents/a1/name", "PATCH /agents/a1/slug", "PATCH /agents/a1/department",
    ]);
  });

  it("needs no more than a name", async () => {
    const { sent } = mockFetch(base);
    const { onDone } = show();
    fireEvent.change(control("Anzeigename"), { target: { value: "Runa" } });
    toLast();
    fireEvent.click(screen.getByRole("button", { name: "Agent anlegen" }));
    await waitFor(() => expect(onDone).toHaveBeenCalled());
    expect(sent).toEqual([{ method: "POST", path: "/agents", body: { slug: "runa", display_name: "Runa", runtime: "claude-code" } }]);
  });

  it("rolls a name that suits the work", async () => {
    const { sent } = mockFetch({ ...base, "POST /api/v1/names/roll?lang=de": { name: "Bela", slug: "bela-7" } });
    show();
    fireEvent.click(screen.getByText("Auftrag", { selector: "li" }));
    fireEvent.change(control("Was ist sein Auftrag?"), { target: { value: "invoices" } });
    fireEvent.click(screen.getByRole("button", { name: "Zurück" }));
    fireEvent.click(screen.getByTitle("Zufälligen Namen würfeln"));
    await waitFor(() => expect(control("Anzeigename")).toHaveValue("Bela"));
    expect(control("Slug")).toHaveValue("bela-7");
    expect(sent[0].body).toEqual({ for: "invoices " });
  });

  it("keeps the answers and shows the reason when the agent is refused", async () => {
    mockFetch({ ...base, "POST /api/v1/agents": refuse(409, "slug is taken") });
    const { onDone, onBack } = show();
    fireEvent.change(control("Anzeigename"), { target: { value: "Runa" } });
    toLast();
    fireEvent.click(screen.getByRole("button", { name: "Agent anlegen" }));
    expect(await screen.findByText("slug is taken")).toBeInTheDocument();
    expect(onDone).not.toHaveBeenCalled();
    fireEvent.click(screen.getByText("Wer"));
    expect(control("Anzeigename")).toHaveValue("Runa");
    fireEvent.click(screen.getByRole("button", { name: "Zurück" }));
    expect(onBack).toHaveBeenCalledOnce();
  });
});
