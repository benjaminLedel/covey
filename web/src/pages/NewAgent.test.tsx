import { beforeEach, expect, it, vi } from "vitest";
import { screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import NewAgent from "./NewAgent";
import { mockFetch, renderWithProviders, testPrincipal, useGerman } from "../test/render";

/* Describing the job is the first way to a new agent, a role the second (#894). */

beforeEach(() => useGerman());

const routes = {
  "/api/v1/templates": [{ id: "t1", name: "Support-Triage", description: "Liest Tickets.", bundle: {} }],
  "POST /api/v1/names/roll": { name: "Runa", slug: "runa" },
  "POST /api/v1/agents": { id: "a9", slug: "runa", display_name: "Runa" },
  "PUT /api/v1/agents/a9/config": {},
};

it("takes the description without a choice before it, and keeps it when a role is looked at", async () => {
  const { calls } = mockFetch(routes);
  renderWithProviders(<NewAgent me={testPrincipal()} />);
  const field = screen.getByRole("textbox", { name: "Was ist sein Auftrag?" });
  const next = screen.getByRole("button", { name: "Weiter" });
  expect(screen.getByRole("link", { name: "Abbrechen" })).toBeInTheDocument();
  expect(next).toBeDisabled();
  await userEvent.type(field, "Du sortierst Rechnungen.");
  expect(next).toBeEnabled();

  await userEvent.click(await screen.findByRole("button", { name: /Support-Triage/ }));
  expect(field).toHaveValue("Du sortierst Rechnungen.");
  await userEvent.click(field);

  await userEvent.click(next);
  await waitFor(() => expect(screen.getByLabelText("Name")).toHaveValue("Runa"));
  await userEvent.click(screen.getByRole("button", { name: /anlegen|Weiter/i }));
  await waitFor(() => expect(calls.some((c) => c.startsWith("PUT") && c.endsWith("/agents/a9/config"))).toBe(true));
  expect(calls.some((c) => c.includes("/instantiate"))).toBe(false);
});

/* The bird fits the work (#901): the name waits for the job, and follows it. */
it("rolls the name for what the agent is to do, and again only when that changes", async () => {
  mockFetch(routes);
  const asked = () =>
    vi
      .mocked(fetch)
      .mock.calls.filter(([url]) => String(url).includes("/names/roll"))
      .map(([, init]) => JSON.parse(String(init?.body)).for);
  renderWithProviders(<NewAgent me={testPrincipal()} />);
  const next = () => userEvent.click(screen.getByRole("button", { name: "Weiter" }));
  await userEvent.type(screen.getByRole("textbox", { name: "Was ist sein Auftrag?" }), "Rechnungen");
  expect(asked()).toEqual([]);
  await next();
  await waitFor(() => expect(screen.getByLabelText("Name")).toHaveValue("Runa"));
  const back = () => userEvent.click(screen.getByRole("button", { name: /Zurück/ }));
  await back();
  await next();
  expect(asked()).toEqual(["Rechnungen"]);
  await back();
  await userEvent.click(await screen.findByRole("button", { name: /Support-Triage/ }));
  await next();
  await waitFor(() => expect(asked()).toEqual(["Rechnungen", "Support-Triage Liest Tickets."]));
});
