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

/* What the agent works with (#917): what is there, what fits the job, and the
   rest only when asked for. */
it("proposes the systems that fit before the first task", async () => {
  mockFetch({
    ...routes,
    "/api/v1/agents/a9/systems": [
        { name: "zammad", label: "Zammad", kind: "builtin", enabled: true, access: true },
        { name: "email", label: "Email", kind: "builtin", enabled: true, access: false, suggested: true },
        { name: "jira", label: "Jira", kind: "builtin", enabled: false, access: false },
      ],
    "/api/v1/targets/email/setup": {
      name: "email", label: "Email", enabled: true, credentials: [], webhook: { supported: false }, probe: false, agents: [],
    },
  });
  renderWithProviders(<NewAgent me={testPrincipal()} />);
  await userEvent.type(screen.getByRole("textbox", { name: "Was ist sein Auftrag?" }), "Beantwortet E-Mails.");
  await userEvent.click(screen.getByRole("button", { name: "Weiter" }));
  await waitFor(() => expect(screen.getByLabelText("Name")).toHaveValue("Runa"));
  await userEvent.click(screen.getByRole("button", { name: "Anlegen und weiter" }));

  expect(await screen.findByRole("heading", { name: "Womit soll Runa arbeiten?" })).toBeInTheDocument();
  expect(await screen.findByText("Hat Zugang")).toBeInTheDocument();
  expect(screen.queryByText("Jira")).not.toBeInTheDocument();
  await userEvent.click(screen.getByRole("button", { name: "Weitere Systeme zeigen (1)" }));
  expect(screen.getByText("Jira")).toBeInTheDocument();

  await userEvent.click(screen.getByRole("button", { name: "Email: Verbinden" }));
  const dialog = await screen.findByRole("dialog");
  // Its forms are its own: inside the page's they would send that one, too.
  expect(dialog.closest("form")).toBeNull();
  await userEvent.keyboard("{Escape}");
  await waitFor(() => expect(screen.queryByRole("dialog")).not.toBeInTheDocument());
  await userEvent.click(screen.getByRole("button", { name: "Weiter" }));
  expect(await screen.findByText("Runa ist bereit.")).toBeInTheDocument();
});
