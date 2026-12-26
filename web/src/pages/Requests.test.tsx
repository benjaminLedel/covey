import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import Requests from "./Requests";
import { mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const entry = (id: number, extra = {}) => ({
  id,
  created_at: "2026-01-02T10:00:00Z",
  agent_slug: "ada",
  direction: "out",
  system: "jira",
  method: "GET",
  url: "https://jira.example.org/rest/issue/7?fields=all",
  status: 200,
  duration_ms: 12,
  req_bytes: 0,
  resp_bytes: 5,
  ...extra,
});
const page = (entries: unknown[], extra = {}) => ({
  enabled: true, bodies: true, retention_hours: 72, dropped: 0, systems: ["jira"], entries, ...extra,
});
const agents = [{ id: "a1", slug: "ada", display_name: "Ada" }];

describe("Request log", () => {
  it("asks the server for what is filtered", async () => {
    const { calls } = mockFetch({ "/api/v1/platform/requests": page([entry(1)]), "/api/v1/agents": agents });
    renderWithProviders(<Requests me={testPrincipal()} />);
    // The host goes from the row: the path is what tells requests apart.
    expect(await screen.findByText(/^\/rest\/issue\/7|\/rest\/issue\/7\?fields=all/)).toBeInTheDocument();
    fireEvent.change(screen.getByLabelText("Richtung filtern"), { target: { value: "in" } });
    fireEvent.change(await screen.findByLabelText("Zielsystem filtern"), { target: { value: "jira" } });
    fireEvent.change(await screen.findByLabelText("Agent filtern"), { target: { value: "a1" } });
    fireEvent.click(await screen.findByLabelText("nur Fehler"));
    fireEvent.change(await screen.findByLabelText("Suche in URL und Fehlertext"), { target: { value: " timeout " } });
    await waitFor(() =>
      expect(calls).toContain("GET /api/v1/platform/requests?limit=150&direction=in&system=jira&agent_id=a1&only_errors=true&q=timeout"),
    );
  });

  it("shows a failed request with its error and body only when it is opened", async () => {
    const { calls } = mockFetch({
      "/api/v1/platform/requests/2": entry(2, { status: 0, error: "connection refused", resp_body: "", req_body: '{"a":1}', bodies_shown: true }),
      "/api/v1/platform/requests": page([entry(2, { status: 0, error: "connection refused" })]),
      "/api/v1/agents": agents,
    });
    renderWithProviders(<Requests me={testPrincipal()} />);
    const cell = await screen.findByText("jira", { selector: "td" });
    expect(calls).not.toContain("GET /api/v1/platform/requests/2");
    fireEvent.click(cell);
    expect(await screen.findByText("connection refused")).toBeInTheDocument();
    expect(screen.getByText('{"a":1}')).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Schließen" }));
    expect(screen.queryByText("connection refused")).toBeNull();
  });

  it("empties the log only after the question", async () => {
    let entries = [entry(1)];
    const { sent } = mockFetch({
      "/api/v1/platform/requests": () => page(entries),
      "/api/v1/agents": agents,
      "DELETE /api/v1/platform/requests": () => {
        entries = [];
        return { deleted: 1 };
      },
    });
    renderWithProviders(<Requests me={testPrincipal("security")} />);
    fireEvent.click(await screen.findByRole("button", { name: "Log leeren" }));
    const dialog = screen.getByRole("dialog", { name: "Request-Log leeren?" });
    fireEvent.click(within(dialog).getByRole("button", { name: "Abbrechen" }));
    expect(sent).toEqual([]);
    fireEvent.click(screen.getByRole("button", { name: "Log leeren" }));
    fireEvent.click(within(screen.getByRole("dialog")).getByRole("button", { name: "Log leeren" }));
    expect(await screen.findByText(/^0 Einträge/)).toBeInTheDocument();
    expect(sent.map((s) => `${s.method} ${s.path}`)).toEqual(["DELETE /platform/requests"]);
  });

  it("keeps the question open when the log could not be emptied", async () => {
    mockFetch({ "/api/v1/platform/requests": page([entry(1)]), "/api/v1/agents": agents, "DELETE /api/v1/platform/requests": refuse(500, "log is locked") });
    renderWithProviders(<Requests me={testPrincipal("security")} />);
    fireEvent.click(await screen.findByRole("button", { name: "Log leeren" }));
    const dialog = screen.getByRole("dialog");
    fireEvent.click(within(dialog).getByRole("button", { name: "Log leeren" }));
    expect(await within(dialog).findByRole("alert")).toHaveTextContent("log is locked");
  });

  it("does not offer an auditor to empty it, and says when nothing is recorded", async () => {
    let enabled = true;
    mockFetch({ "/api/v1/platform/requests": () => page([], { enabled, dropped: 4 }), "/api/v1/agents": agents });
    const first = renderWithProviders(<Requests me={testPrincipal("auditor")} />);
    expect(await screen.findByText(/4 verworfen \(Puffer voll\)/)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Log leeren" })).toBeNull();
    first.unmount();
    enabled = false;
    renderWithProviders(<Requests me={testPrincipal()} />);
    expect(await screen.findByText("Request-Log ist abgeschaltet")).toBeInTheDocument();
    expect(screen.queryByRole("table")).toBeNull();
  });
});
