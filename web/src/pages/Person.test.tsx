import { describe, it, expect, beforeEach } from "vitest";
import { fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter, Route, Routes } from "react-router";
import PersonPage from "./Person";
import { mockFetch, refuse, testPrincipal, useGerman } from "../test/render";

const HUMAN_ID = "99999999-8888-7777-6666-555555555555";

beforeEach(() => useGerman());

describe("Person in einer anderen Organisation", () => {
  // The same case as the agent page (#263): signing in again returns to
  // /people/<id>, and in the organisation the new session works in that person
  // answers 404. /profile leads here too, with the id of a seat.
  it("führt bei 404 zur Startseite, ohne erneut zu fragen", async () => {
    const { calls } = mockFetch({ "/api/v1/org/chart": { humans: [], agents: [], departments: [] } });
    // The client's own default retries on purpose: the page has to override it.
    const qc = new QueryClient({ defaultOptions: { queries: { gcTime: 0 } } });
    render(
      <QueryClientProvider client={qc}>
        <MemoryRouter initialEntries={[`/people/${HUMAN_ID}`]}>
          <Routes>
            <Route path="/people/:id" element={<PersonPage me={testPrincipal()} />} />
            <Route path="/agents" element={<p>Startseite</p>} />
          </Routes>
        </MemoryRouter>
      </QueryClientProvider>,
    );

    expect(await screen.findByText("Startseite")).toBeInTheDocument();
    expect(calls.filter((c) => c === `GET /api/v1/org/humans/${HUMAN_ID}`)).toHaveLength(1);
  });
});

const me = testPrincipal();
const person = (extra = {}) => ({
  id: HUMAN_ID, org_id: me.OrgID, email: "ada@example.org", display_name: "Ada", role: "auditor", job_title: "Bookkeeper",
  identities: {}, phone: "", responsibilities: "", custom: {}, created_at: "2026-01-01T00:00:00Z", ...extra,
});
const chart = { humans: [person(), person({ id: "b", display_name: "Grace", manager_id: HUMAN_ID })], agents: [], departments: [] };
const base = {
  "/api/v1/org/chart": chart,
  "/api/v1/org/profile-fields": [{ id: "f1", key: "location", label: "Location" }],
  [`/api/v1/org/humans/${HUMAN_ID}`]: person(),
};
const show = (role = "org_admin", id = HUMAN_ID) => {
  const qc = new QueryClient({ defaultOptions: { queries: { gcTime: 0, retry: false } } });
  return render(
    <QueryClientProvider client={qc}>
      <MemoryRouter initialEntries={[`/people/${id}`]}>
        <Routes>
          <Route path="/people/:id" element={<PersonPage me={testPrincipal(role)} />} />
          <Route path="/administration/members" element={<p>The members</p>} />
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>,
  );
};

describe("Somebody else's access", () => {
  it("changes a role only when another one is chosen and saved, and shows the refusal", async () => {
    const { sent } = mockFetch({ ...base, [`PATCH /api/v1/users/${HUMAN_ID}`]: refuse(409, "last admin") });
    show();
    fireEvent.click(await screen.findByRole("button", { name: "Ändern" }));
    const save = screen.getByRole("button", { name: "Rolle speichern" });
    expect(screen.getByRole("radio", { name: /^Auditor.*Aktuell/ })).toBeChecked();
    expect(save).toBeDisabled();
    fireEvent.click(screen.getByRole("radio", { name: /^Security/ }));
    expect(sent).toEqual([]);
    fireEvent.click(save);
    expect(await screen.findByText("last admin")).toBeInTheDocument();
    expect(sent).toEqual([{ method: "PATCH", path: `/users/${HUMAN_ID}`, body: { role: "security" } }]);
  });

  it("sets a new password of a sensible length and closes the form", async () => {
    const { sent } = mockFetch({ ...base, [`PATCH /api/v1/users/${HUMAN_ID}`]: {} });
    show();
    fireEvent.click(await screen.findByRole("button", { name: "Passwort zurücksetzen" }));
    const field = screen.getByLabelText(/^Neues Passwort/);
    fireEvent.change(field, { target: { value: "short" } });
    expect(screen.getByRole("button", { name: "Setzen" })).toBeDisabled();
    fireEvent.change(field, { target: { value: "long-enough" } });
    fireEvent.click(screen.getByRole("button", { name: "Setzen" }));
    await waitFor(() => expect(screen.queryByLabelText(/^Neues Passwort/)).toBeNull());
    expect(sent[0].body).toEqual({ password: "long-enough" });
  });

  it("removes a person only after the question, and leads back to the members", async () => {
    const { sent } = mockFetch({ ...base, [`DELETE /api/v1/users/${HUMAN_ID}`]: {} });
    show();
    fireEvent.click(await screen.findByRole("button", { name: "Entfernen" }));
    let ask = screen.getByRole("alertdialog");
    expect(ask).toHaveTextContent("Ada wirklich entfernen?");
    fireEvent.click(within(ask).getByRole("button", { name: "Abbrechen" }));
    expect(screen.queryByRole("alertdialog")).toBeNull();
    expect(sent).toEqual([]);
    fireEvent.click(screen.getByRole("button", { name: "Entfernen" }));
    ask = screen.getByRole("alertdialog");
    fireEvent.click(within(ask).getByRole("button", { name: "Entfernen" }));
    expect(await screen.findByText("The members")).toBeInTheDocument();
    expect(sent.map((s) => `${s.method} ${s.path}`)).toEqual([`DELETE /users/${HUMAN_ID}`]);
  });

  it("saves the profile with the fields the organisation added", async () => {
    const { sent } = mockFetch({ ...base, [`PATCH /api/v1/users/${HUMAN_ID}`]: refuse(400, "phone is not valid") });
    show();
    fireEvent.change(await screen.findByLabelText("Location"), { target: { value: "Berlin" } });
    fireEvent.change(screen.getByLabelText("Telefon"), { target: { value: "abc" } });
    fireEvent.click(screen.getByRole("button", { name: "Speichern" }));
    expect(await screen.findByText("phone is not valid")).toBeInTheDocument();
    expect(sent[0].body).toEqual({ job_title: "Bookkeeper", identities: {}, phone: "abc", responsibilities: "", custom: { location: "Berlin" } });
  });

  it("is only readable for anybody but the admin", async () => {
    mockFetch(base);
    show("agent_owner");
    expect(await screen.findByText("Bookkeeper", { selector: "dd" })).toBeInTheDocument();
    expect(screen.queryByRole("button")).toBeNull();
    expect(screen.queryByText("Rolle und Zugang")).toBeNull();
    // Who reports to them is known to everybody.
    expect(await screen.findByText("Grace")).toBeInTheDocument();
  });
});

describe("One's own page", () => {
  it("changes the photo, but neither the own role nor removes oneself", async () => {
    let photo: string | undefined;
    const { sent } = mockFetch({
      ...base,
      [`/api/v1/org/humans/${me.ID}`]: () => person({ id: me.ID, photo_id: photo }),
      "PUT /api/v1/me/photo": () => {
        photo = "p1";
        return { photo_id: "p1" };
      },
      "DELETE /api/v1/me/photo": refuse(500, "storage down"),
      "/api/v1/auth/sessions": [],
      "/api/v1/auth/api-keys": [],
      "/api/v1/auth/memberships": [],
      "/api/v1/auth/notifications": { prefs: {}, disabled: [] },
    });
    const { container } = show("org_admin", me.ID);
    await screen.findByRole("button", { name: "Foto ändern" });
    expect(screen.queryByText("Rolle und Zugang")).toBeNull();
    const file = new File(["x"], "ada.png", { type: "image/png" });
    fireEvent.change(container.querySelector('input[type="file"]')!, { target: { files: [file] } });
    fireEvent.click(await screen.findByRole("button", { name: "Foto entfernen" }));
    expect(await screen.findByText(/^Das Foto konnte nicht gespeichert werden/)).toBeInTheDocument();
    expect((sent[0].body as FormData).get("file")).toBeInstanceOf(File);
    expect(sent.map((s) => s.method)).toEqual(["PUT", "DELETE"]);
  });
});
