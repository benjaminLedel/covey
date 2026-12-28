import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import SSOSettings from "./SSOSettings";
import { control, mockFetch, refuse, renderWithProviders, testPrincipal, useGerman } from "../test/render";

beforeEach(() => useGerman());

const config = { issuer: "https://login.example.org", client_id: "covey", default_role: "auditor", required: false };
const open = { domain: "example.org", token: "covey-verify=1", record: "_covey.example.org" };
const proven = { ...open, verified_at: "2026-01-01T00:00:00Z" };

describe("Single sign-on settings", () => {
  it("asks the server nothing and shows nothing to somebody who is not the org admin", () => {
    const { calls } = mockFetch({});
    const { container } = renderWithProviders(<SSOSettings me={testPrincipal("security")} />);
    expect(container).toBeEmptyDOMElement();
    expect(calls).toEqual([]);
  });

  it("keeps the form and shows the reason when the provider cannot be reached", async () => {
    const { sent } = mockFetch({
      "/api/v1/org/sso": { available: true, domains: [] },
      "PUT /api/v1/org/sso": refuse(400, "issuer does not answer"),
    });
    renderWithProviders(<SSOSettings me={testPrincipal()} />);
    expect(await screen.findByText("Noch nicht eingerichtet.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Einrichten" }));
    fireEvent.change(control("Issuer-URL"), { target: { value: "https://login.example.org" } });
    fireEvent.change(control("Client-ID"), { target: { value: "covey" } });
    expect(control("Client-Secret")).toHaveAttribute("type", "password");
    fireEvent.change(control("Client-Secret"), { target: { value: "s3cret" } });
    fireEvent.click(screen.getByRole("button", { name: "Speichern" }));
    expect(await screen.findByText("issuer does not answer")).toBeInTheDocument();
    expect(control("Client-ID")).toHaveValue("covey");
    expect(sent).toEqual([
      { method: "PUT", path: "/org/sso", body: { issuer: "https://login.example.org", client_id: "covey", secret: "s3cret", default_role: "auditor" } },
    ]);
  });

  it("does not send the stored secret back into the form when editing", async () => {
    mockFetch({ "/api/v1/org/sso": { available: true, config: { ...config, last_error: "invalid_client" }, domains: [] } });
    renderWithProviders(<SSOSettings me={testPrincipal()} />);
    expect(await screen.findByText("invalid_client")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Ändern" }));
    expect(control("Client-Secret")).toHaveValue("");
    expect(control("Client-Secret")).toHaveAttribute("placeholder", "leer lassen, um das gespeicherte zu behalten");
    expect(control("Issuer-URL")).toHaveValue("https://login.example.org");
  });

  it("can only be required by somebody who came in through it, with a proven domain, after a question", async () => {
    let status: Record<string, unknown> = { available: true, config, domains: [open], signed_in_via_sso: true };
    const { sent } = mockFetch({
      "/api/v1/org/sso": () => status,
      "POST /api/v1/org/sso/domains/example.org/verify": () => {
        status = { ...status, domains: [proven] };
        return proven;
      },
      "PUT /api/v1/org/sso/required": { rewritten: 2 },
    });
    const ask = vi.spyOn(window, "confirm").mockReturnValue(false);
    renderWithProviders(<SSOSettings me={testPrincipal()} />);
    const require = await screen.findByRole("button", { name: "Vorschreiben" });
    expect(require).toBeDisabled();
    fireEvent.click(screen.getByRole("button", { name: "Prüfen" }));
    await waitFor(() => expect(require).toBeEnabled());
    fireEvent.click(require);
    expect(ask).toHaveBeenCalledWith(expect.stringContaining("Passwörter aller Konten"));
    expect(sent.filter((s) => s.path.endsWith("/required"))).toEqual([]);
    ask.mockReturnValue(true);
    fireEvent.click(require);
    expect(await screen.findByText(/2 Konten melden sich jetzt nur noch/)).toBeInTheDocument();
    expect(sent.at(-1)).toEqual({ method: "PUT", path: "/org/sso/required", body: { required: true } });
  });

  it("stays locked for an admin who signed in with a password", async () => {
    mockFetch({ "/api/v1/org/sso": { available: true, config, domains: [proven], signed_in_via_sso: false } });
    renderWithProviders(<SSOSettings me={testPrincipal()} />);
    expect(await screen.findByRole("button", { name: "Vorschreiben" })).toBeDisabled();
    expect(screen.getByText(/Melde dich zuerst selbst einmal per Single Sign-on an/)).toBeInTheDocument();
  });

  it("says why the provider or a domain stays", async () => {
    mockFetch({
      "/api/v1/org/sso": { available: true, config, domains: [open] },
      "DELETE /api/v1/org/sso": refuse(409, "still required"),
      "DELETE /api/v1/org/sso/domains/example.org": refuse(500, "domain is held"),
    });
    vi.spyOn(window, "confirm").mockReturnValue(true);
    renderWithProviders(<SSOSettings me={testPrincipal()} />);
    const row = (await screen.findByText("example.org")).closest("tr")!;
    fireEvent.click(within(row).getByRole("button", { name: "Entfernen" }));
    expect(await screen.findByText("domain is held")).toBeInTheDocument();
    fireEvent.click(screen.getAllByRole("button", { name: "Entfernen" })[0]);
    expect(await screen.findByText("still required")).toBeInTheDocument();
  });

  it("offers to confirm a domain without DNS only to the instance's system admin", async () => {
    const { sent } = mockFetch({
      "/api/v1/org/sso": { available: true, config, domains: [open] },
      "POST /api/v1/org/sso/domains/example.org/confirm": proven,
    });
    const first = renderWithProviders(<SSOSettings me={testPrincipal()} />);
    const row = (await screen.findByText("example.org")).closest("tr")!;
    expect(row).toHaveTextContent("covey-verify=1");
    expect(within(row).queryByRole("button", { name: "Ohne DNS bestätigen" })).toBeNull();
    first.unmount();

    vi.spyOn(window, "confirm").mockReturnValue(true);
    renderWithProviders(<SSOSettings me={testPrincipal("org_admin", "system_admin")} />);
    fireEvent.click(await screen.findByRole("button", { name: "Ohne DNS bestätigen" }));
    await waitFor(() => expect(sent).toHaveLength(1));
    expect(sent[0].path).toBe("/org/sso/domains/example.org/confirm");
  });

  it("adds a domain and says why one is not accepted", async () => {
    mockFetch({
      "/api/v1/org/sso": { available: true, config, domains: [] },
      "POST /api/v1/org/sso/domains": refuse(409, "domain belongs to another organisation"),
    });
    renderWithProviders(<SSOSettings me={testPrincipal()} />);
    const add = await screen.findByRole("button", { name: "Hinzufügen" });
    expect(add).toBeDisabled();
    fireEvent.change(screen.getByLabelText("Domain"), { target: { value: "example.net" } });
    fireEvent.click(add);
    expect(await screen.findByText("domain belongs to another organisation")).toBeInTheDocument();
    expect(screen.getByLabelText("Domain")).toHaveValue("example.net");
  });
});
