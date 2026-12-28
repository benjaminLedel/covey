import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import AccountSettings from "./AccountSettings";
import { mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const session = (i: number, current = false) => ({
  created_at: `2026-01-0${i}T10:00:00Z`,
  expires_at: `2026-02-0${i}T10:00:00Z`,
  current,
});
const account = {
  "/api/v1/auth/memberships": [],
  "/api/v1/auth/api-keys": [],
};

describe("Account settings", () => {
  it("deletes the account from one's own workspace only, with the password (#1001)", async () => {
    const { sent } = mockFetch({
      ...account,
      "/api/v1/auth/sessions": [session(1, true)],
      "POST /api/v1/me/account/delete": refuse(403, "the password is not correct"),
    });
    const member = renderWithProviders(<AccountSettings me={testPrincipal()} part="account" />);
    expect(await screen.findByRole("button", { name: "Ändern" })).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Konto löschen" })).not.toBeInTheDocument();
    member.unmount();

    renderWithProviders(<AccountSettings me={{ ...testPrincipal(), Personal: true }} part="account" />);
    fireEvent.click(await screen.findByRole("button", { name: "Konto löschen" }));
    const go = screen.getByRole("button", { name: "Konto endgültig löschen" });
    expect(go).toBeDisabled();
    fireEvent.change(screen.getByLabelText("Dein Passwort"), { target: { value: "wrong" } });
    fireEvent.click(go);
    expect(await screen.findByText(/password is not correct/)).toBeInTheDocument();
    expect(sent).toEqual([{ method: "POST", path: "/me/account/delete", body: { password: "wrong" } }]);
  });

  it("changes the password with the current one, and not with one that is too short", async () => {
    const { sent } = mockFetch({
      ...account,
      "/api/v1/auth/sessions": [session(1, true)],
      "PATCH /api/v1/auth/me": refuse(403, "current password is wrong"),
    });
    renderWithProviders(<AccountSettings me={testPrincipal()} part="account" />);
    const button = await screen.findByRole("button", { name: "Ändern" });
    fireEvent.change(screen.getByLabelText("Aktuelles Passwort"), { target: { value: "old-secret" } });
    fireEvent.change(screen.getByLabelText("Neues Passwort"), { target: { value: "short" } });
    expect(button).toBeDisabled();
    fireEvent.change(screen.getByLabelText("Neues Passwort"), { target: { value: "long-enough" } });
    fireEvent.click(button);
    expect(await screen.findByText(/current password is wrong/)).toBeInTheDocument();
    expect(sent).toEqual([
      { method: "PATCH", path: "/auth/me", body: { password: "long-enough", current_password: "old-secret" } },
    ]);
  });

  it("saves the display name without the spaces around it", async () => {
    const { sent } = mockFetch({
      ...account,
      "/api/v1/auth/sessions": [],
      "PATCH /api/v1/auth/me": {},
    });
    renderWithProviders(<AccountSettings me={testPrincipal()} part="account" />);
    const save = screen.getByRole("button", { name: "Speichern" });
    expect(save).toBeDisabled();
    fireEvent.change(screen.getByLabelText("Anzeigename"), { target: { value: " Ada " } });
    fireEvent.click(save);
    expect(await screen.findByText("Anzeigename gespeichert.")).toBeInTheDocument();
    expect(sent[0].body).toEqual({ display_name: "Ada" });
  });

  it("puts this session first, folds a long list and ends the others", async () => {
    let list = [session(1), session(2), session(3), session(4), session(5, true)];
    const { sent } = mockFetch({
      ...account,
      "/api/v1/auth/sessions": () => list,
      "DELETE /api/v1/auth/sessions": () => {
        list = [session(5, true)];
        return { revoked: 4 };
      },
    });
    renderWithProviders(<AccountSettings me={testPrincipal()} part="account" />);
    const own = await screen.findByText("diese Sitzung");
    expect(screen.getAllByText(/^angemeldet/)).toHaveLength(4);
    expect(own.closest(".ps-row")).toHaveTextContent("5.1.2026");
    fireEvent.click(screen.getByRole("button", { expanded: false }));
    expect(screen.getAllByText(/^angemeldet/)).toHaveLength(5);
    fireEvent.click(screen.getByRole("button", { name: "Andere beenden" }));
    await waitFor(() => expect(screen.getAllByText(/^angemeldet/)).toHaveLength(1));
    expect(screen.queryByRole("button", { name: "Andere beenden" })).toBeNull();
    expect(sent[0]).toMatchObject({ method: "DELETE", path: "/auth/sessions" });
  });

  it("does not leave somebody thinking the other sessions are over", async () => {
    const s = (id: number, current = false) => ({ id, current, created_at: "2026-01-05T10:00:00Z", expires_at: "2026-02-05T10:00:00Z" });
    mockFetch({ "/api/v1/auth/sessions": [s(1, true), s(2)], "DELETE /api/v1/auth/sessions": refuse(500, "sessions are locked") });
    renderWithProviders(<AccountSettings me={testPrincipal()} part="account" />);
    fireEvent.click(await screen.findByRole("button", { name: "Andere beenden" }));
    expect(await screen.findByText("sessions are locked")).toHaveAttribute("role", "alert");
  });

  it("sends only the switch that changed, and offers none the installation turned off", async () => {
    const { sent } = mockFetch({
      "/api/v1/auth/notifications": { prefs: { decision: true, task: false, cost: true, ops: true }, disabled: ["cost"] },
      "PUT /api/v1/auth/notifications": { prefs: { decision: true, task: true, cost: true, ops: true }, disabled: ["cost"] },
    });
    renderWithProviders(<AccountSettings me={testPrincipal()} part="reach" />);
    const task = await screen.findByRole("checkbox", { name: /Aufgaben fertig/ });
    await waitFor(() => expect(task).toBeEnabled());
    const cost = screen.getByRole("checkbox", { name: /^Kosten/ });
    expect(cost).toBeDisabled();
    expect(cost).not.toBeChecked();
    fireEvent.click(task);
    await waitFor(() => expect(task).toBeChecked());
    expect(sent).toEqual([{ method: "PUT", path: "/auth/notifications", body: { task: true } }]);
  });
});
