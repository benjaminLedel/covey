import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import LoginCard from "./LoginCard";
import { mockFetch, refuse, renderWithProviders, useGerman } from "../test/render";

beforeEach(() => useGerman());

const closed = { mode: "off", site_name: "covey", source: "" };
const noSSO = { "/api/v1/public/signup-state": closed, "/api/v1/public/sso/discover": { sso: false } };

const type = (label: string, value: string) => fireEvent.change(screen.getByLabelText(label), { target: { value } });

describe("Sign-in card", () => {
  it("signs in with what was typed and hands over", async () => {
    const onLogin = vi.fn();
    const { sent } = mockFetch({ ...noSSO, "POST /api/v1/auth/login": {} });
    renderWithProviders(<LoginCard onLogin={onLogin} />);
    type("E-Mail", "ada@example.org");
    type("Passwort", "correct horse");
    fireEvent.click(screen.getByRole("button", { name: "Anmelden" }));
    await waitFor(() => expect(onLogin).toHaveBeenCalledOnce());
    expect(sent).toEqual([
      { method: "POST", path: "/auth/login", body: { email: "ada@example.org", password: "correct horse" } },
    ]);
  });

  it("says that the sign-in failed without saying whether the address exists, and lets one try again", async () => {
    const onLogin = vi.fn();
    mockFetch({ ...noSSO, "POST /api/v1/auth/login": refuse(401, "no such account") });
    renderWithProviders(<LoginCard onLogin={onLogin} />);
    type("E-Mail", "ada@example.org");
    type("Passwort", "wrong");
    fireEvent.click(screen.getByRole("button", { name: "Anmelden" }));
    expect(await screen.findByText(/E-Mail oder Passwort falsch/)).toBeInTheDocument();
    expect(screen.queryByText(/no such account/)).toBeNull();
    expect(screen.getByRole("button", { name: "Anmelden" })).toBeEnabled();
    expect(onLogin).not.toHaveBeenCalled();
  });

  it("offers the public providers this installation has, and not beside a required sign-on (#1017)", async () => {
    const state = { ...closed, signin: ["apple", "google", "later"] };
    mockFetch({ "/api/v1/public/signup-state": state, "/api/v1/public/sso/discover": { sso: true, required: true } });
    renderWithProviders(<LoginCard onLogin={() => {}} />);
    expect(await screen.findByRole("link", { name: "Weiter mit Apple" })).toHaveAttribute("href", expect.stringMatching(/^\/api\/signin\/apple\/start/));
    expect(screen.getAllByRole("link", { name: /^Weiter mit/ })).toHaveLength(2);
    type("E-Mail", "ada@example.org");
    await waitFor(() => expect(screen.queryByRole("link", { name: "Weiter mit Apple" })).toBeNull());
  });

  it("offers the provider of the address's organisation beside the password", async () => {
    mockFetch({
      "/api/v1/public/signup-state": closed,
      "/api/v1/public/sso/discover": { sso: true, required: false, org_name: "Example" },
    });
    renderWithProviders(<LoginCard onLogin={() => {}} />);
    type("E-Mail", "ada@example.org");
    expect(await screen.findByRole("button", { name: "Mit Example anmelden" })).toBeInTheDocument();
    expect(screen.getByLabelText("Passwort")).toBeInTheDocument();
  });

  it("takes the password field away where the organisation requires its provider", async () => {
    mockFetch({
      "/api/v1/public/signup-state": closed,
      "/api/v1/public/sso/discover": { sso: true, required: true },
    });
    renderWithProviders(<LoginCard onLogin={() => {}} />);
    type("E-Mail", "ada@example.org");
    expect(await screen.findByRole("button", { name: "Mit Single Sign-on anmelden" })).toBeInTheDocument();
    expect(screen.queryByLabelText("Passwort")).toBeNull();
  });

  it("switches to the provider when the server refuses the password for that reason", async () => {
    mockFetch({ ...noSSO, "POST /api/v1/auth/login": refuse(409, "sso required") });
    renderWithProviders(<LoginCard onLogin={() => {}} />);
    type("E-Mail", "ada@example.org");
    type("Passwort", "correct horse");
    fireEvent.click(screen.getByRole("button", { name: "Anmelden" }));
    expect(await screen.findByText("Diese Adresse meldet sich per Single Sign-on an.")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Mit Single Sign-on anmelden" })).toBeInTheDocument();
    expect(screen.queryByLabelText("Passwort")).toBeNull();
  });

  it("explains an expired session and a failed return from the provider", async () => {
    mockFetch(noSSO);
    const first = renderWithProviders(<LoginCard onLogin={() => {}} />, { route: "/anmelden?weiter=/agents" });
    expect(screen.getByRole("status")).toHaveTextContent("Deine Sitzung ist abgelaufen");
    first.unmount();
    const second = renderWithProviders(<LoginCard onLogin={() => {}} />, { route: "/anmelden?sso_error=no_email" });
    expect(screen.getByRole("alert")).toHaveTextContent("hat keine E-Mail-Adresse mitgeschickt");
    second.unmount();
    renderWithProviders(<LoginCard onLogin={() => {}} />, { route: "/anmelden?sso_error=something-new" });
    expect(screen.getByRole("alert")).toHaveTextContent("hat nicht geklappt");
  });

  it("leads to the registration only where the installation takes one", async () => {
    let mode = "off";
    mockFetch({ ...noSSO, "/api/v1/public/signup-state": () => ({ ...closed, mode }) });
    const first = renderWithProviders(<LoginCard onLogin={() => {}} />);
    expect(await screen.findByRole("link", { name: "Passwort vergessen?" })).toHaveAttribute("href", "/reset");
    expect(screen.queryByRole("link", { name: "Registrieren" })).toBeNull();
    first.unmount();
    mode = "open";
    renderWithProviders(<LoginCard onLogin={() => {}} />);
    expect(await screen.findByRole("link", { name: "Registrieren" })).toBeInTheDocument();
  });
});
