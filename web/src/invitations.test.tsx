import { beforeEach, describe, expect, it, vi } from "vitest";
import { screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import App from "./App";
import InvitationNotice from "./components/InvitationNotice";
import { keepInvitation, keptInvitation, type Invitation } from "./invitations";
import Users from "./pages/Users";
import Invite from "./public/Invite";
import { mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "./test/render";

/* Inviting people into an organisation, and answering (#1026). */

const inv: Invitation = {
  id: "i1", org_id: "o2", org_name: "Globex", email: "ada@example.org", role: "member", invited_by: "Bo",
  created_at: "2026-12-30T10:00:00Z", expires_at: "2099-01-06T10:00:00Z",
};
const state = { mode: "open", signin: [], site_name: "covey", source: "" };

beforeEach(() => {
  useGerman();
  sessionStorage.clear();
  vi.stubGlobal("EventSource", class { addEventListener() {} close() {} });
});

describe("the administrator", () => {
  it("invites by address and role, and takes an invitation back", async () => {
    let open: Invitation[] = [];
    const { sent } = mockFetch({
      "/api/v1/users": [],
      "/api/v1/org/invitations": () => open,
      "/api/v1/public/signup-state": state,
      "POST /api/v1/org/invitations": () => {
        open = [inv];
        return inv;
      },
      "DELETE /api/v1/org/invitations/i1": () => {
        open = [];
        return { ok: true };
      },
    });
    renderWithProviders(<Users me={testPrincipal()} />);
    await userEvent.click(await screen.findByRole("button", { name: "Einladen" }));
    await userEvent.type(screen.getByLabelText("E-Mail"), "ada@example.org");
    await userEvent.click(screen.getByRole("button", { name: "Einladung senden" }));
    expect(await screen.findByText(/an ada@example.org ist unterwegs/)).toBeInTheDocument();
    expect(sent[0]).toEqual({ method: "POST", path: "/org/invitations", body: { email: "ada@example.org", role: "member", lang: "de" } });
    await userEvent.click(await screen.findByRole("button", { name: "Zurückziehen" }));
    await waitFor(() => expect(screen.queryByText("Offene Einladungen")).not.toBeInTheDocument());
  });

  it("is told that nobody can register where registration is closed", async () => {
    mockFetch({ "/api/v1/users": [], "/api/v1/org/invitations": [], "/api/v1/public/signup-state": { ...state, mode: "off" } });
    renderWithProviders(<Users me={testPrincipal()} />);
    await userEvent.click(await screen.findByRole("button", { name: "Einladen" }));
    expect(await screen.findByText(/nimmt keine Registrierungen an/)).toBeInTheDocument();
  });
});

describe("the invited person", () => {
  it("reads who invites before signing in, and the tab remembers it", async () => {
    mockFetch({ "POST /api/v1/public/invitation": inv, "/api/v1/public/signup-state": state });
    renderWithProviders(<Invite />, { route: "/invite?token=t0k3n" });
    expect(await screen.findByText(/Bo möchte dich bei Globex dabeihaben/)).toBeInTheDocument();
    expect(await screen.findByRole("link", { name: "Konto erstellen" })).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Beitreten" })).not.toBeInTheDocument();
    expect(keptInvitation()).toBe("t0k3n");
  });

  it("is asked again after signing in, and joins by a click only", async () => {
    keepInvitation("t0k3n");
    const { sent } = mockFetch({
      "/api/v1/auth/me": testPrincipal(),
      "POST /api/v1/public/invitation": inv,
      "POST /api/v1/me/invitations/accept": { org_id: "o2" },
      "POST /api/v1/auth/switch-org": testPrincipal(),
    });
    renderWithProviders(<App />);
    const join = await screen.findByRole("button", { name: "Beitreten" });
    expect(sent.map((s) => s.path)).toEqual(["/public/invitation"]);
    expect(keptInvitation()).toBeNull();
    await userEvent.click(join);
    await waitFor(() =>
      expect(sent.slice(1, 3)).toEqual([
        { method: "POST", path: "/me/invitations/accept", body: { token: "t0k3n" } },
        { method: "POST", path: "/auth/switch-org", body: { org_id: "o2" } },
      ]),
    );
  });

  it("hears that a link is used up, and is not sent back to it", async () => {
    keepInvitation("old");
    mockFetch({ "POST /api/v1/public/invitation": refuse(410, "gone") });
    renderWithProviders(<Invite me={testPrincipal()} />, { route: "/invite?token=old" });
    expect(await screen.findByText("Diese Einladung gilt nicht mehr")).toBeInTheDocument();
    expect(keptInvitation()).toBeNull();
  });

  it("finds it without the link, and can decline", async () => {
    let open = [inv];
    mockFetch({
      "/api/v1/me/invitations": () => open,
      "DELETE /api/v1/me/invitations/i1": () => {
        open = [];
        return { ok: true };
      },
    });
    renderWithProviders(<InvitationNotice onSwitched={() => {}} />);
    expect(await screen.findByText(/Globex lädt dich ein/)).toBeInTheDocument();
    await userEvent.click(screen.getByRole("button", { name: "Ablehnen" }));
    await waitFor(() => expect(screen.queryByText(/Globex/)).not.toBeInTheDocument());
  });
});
