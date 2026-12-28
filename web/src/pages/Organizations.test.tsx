import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import Organizations, { ProfileFieldsSettings } from "./Organizations";
import { control, mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const me = testPrincipal("org_admin", "system_admin");
const own = { id: me.OrgID, name: "Example", human_count: 3, agent_count: 2, fleet_killed: false };
const other = { id: "o2", name: "Other", human_count: 1, agent_count: 5, fleet_killed: true };

const row = async (name: string) => (await screen.findByText(name)).closest(".card") as HTMLElement;

describe("Organisations of the installation", () => {
  it("does not let anybody delete the organisation they are in", async () => {
    mockFetch({ "/api/v1/platform/orgs": [own, other] });
    renderWithProviders(<Organizations me={me} />);
    expect(within(await row("Example")).getByRole("button", { name: "Löschen" })).toBeDisabled();
    expect(within(await row("Other")).getByRole("button", { name: "Löschen" })).toBeEnabled();
    expect(await row("Other")).toHaveTextContent("Flotte gestoppt");
  });

  it("deletes one only after the question that names it, and shows what the server objects to", async () => {
    const { sent } = mockFetch({
      "/api/v1/platform/orgs": [own, other],
      "DELETE /api/v1/platform/orgs/o2": refuse(409, "organisation still has running agents"),
    });
    const ask = vi.spyOn(window, "confirm").mockReturnValue(false);
    renderWithProviders(<Organizations me={me} />);
    const remove = within(await row("Other")).getByRole("button", { name: "Löschen" });
    fireEvent.click(remove);
    expect(ask).toHaveBeenCalledWith("Organisation „Other“ mit allen Agenten und Nutzern löschen?");
    expect(sent).toEqual([]);
    ask.mockReturnValue(true);
    fireEvent.click(remove);
    expect(await screen.findByText("organisation still has running agents")).toBeInTheDocument();
    expect(sent).toEqual([{ method: "DELETE", path: "/platform/orgs/o2", body: undefined }]);
  });

  it("creates one without an admin, but not with half of one", async () => {
    let orgs = [own];
    const { sent } = mockFetch({
      "/api/v1/platform/orgs": () => orgs,
      "POST /api/v1/platform/orgs": () => {
        orgs = [own, other];
        return other;
      },
    });
    renderWithProviders(<Organizations me={me} />);
    fireEvent.change(control("Name der Organisation"), { target: { value: "Other" } });
    fireEvent.change(control("Admin E-Mail"), { target: { value: "ada@example.org" } });
    fireEvent.click(screen.getByRole("button", { name: "Anlegen" }));
    expect(control("Admin Name")).toBeInvalid();
    expect(sent).toEqual([]);
    fireEvent.change(control("Admin E-Mail"), { target: { value: "" } });
    fireEvent.click(screen.getByRole("button", { name: "Anlegen" }));
    expect(await row("Other")).toBeInTheDocument();
    expect(sent[0].body).toEqual({ name: "Other", admin_email: "", admin_name: "", admin_password: "" });
    expect(control("Name der Organisation")).toHaveValue("");
  });

  it("renames in place", async () => {
    const { sent } = mockFetch({
      "/api/v1/platform/orgs": [own, other],
      "PATCH /api/v1/platform/orgs/o2": {},
    });
    renderWithProviders(<Organizations me={me} />);
    fireEvent.click(within(await row("Other")).getByRole("button", { name: "Umbenennen" }));
    fireEvent.change(screen.getByDisplayValue("Other"), { target: { value: "Another" } });
    fireEvent.click(screen.getByRole("button", { name: "Speichern" }));
    await waitFor(() => expect(sent).toEqual([{ method: "PATCH", path: "/platform/orgs/o2", body: { name: "Another" } }]));
  });

  it("shows no form to a role the server turns away", async () => {
    mockFetch({ "/api/v1/platform/orgs": refuse(403, "forbidden") });
    renderWithProviders(<Organizations me={testPrincipal("auditor")} />);
    expect(await screen.findByText(/hat auf die Mandanten-Verwaltung keinen Zugriff/)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Anlegen" })).toBeNull();
  });
});

describe("Profile fields of an organisation", () => {
  it("adds one, and deletes one with its values only after a question", async () => {
    let fields = [{ id: "f1", key: "location", label: "Location" }];
    const { sent } = mockFetch({
      "/api/v1/org/profile-fields": () => fields,
      "POST /api/v1/org/profile-fields": refuse(409, "field exists"),
      "DELETE /api/v1/org/profile-fields/f1": () => {
        fields = [];
        return {};
      },
    });
    renderWithProviders(<ProfileFieldsSettings />);
    fireEvent.change(await screen.findByPlaceholderText("z. B. Standort"), { target: { value: "Location" } });
    fireEvent.click(screen.getByRole("button", { name: "Hinzufügen" }));
    expect(await screen.findByText("field exists")).toBeInTheDocument();
    expect(sent[0].body).toEqual({ label: "Location" });

    const ask = vi.spyOn(window, "confirm").mockReturnValue(false);
    fireEvent.click(await screen.findByRole("button", { name: "Löschen" }));
    expect(ask).toHaveBeenCalledWith("Profilfeld „Location“ samt aller erfassten Werte löschen?");
    expect(sent).toHaveLength(1);
    ask.mockReturnValue(true);
    fireEvent.click(screen.getByRole("button", { name: "Löschen" }));
    expect(await screen.findByText("Noch keine zusätzlichen Profilfelder definiert.")).toBeInTheDocument();
  });
});
