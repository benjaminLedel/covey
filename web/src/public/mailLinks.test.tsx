import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import { merkeSprache } from "../i18n";
import Reset from "./Reset";
import Verify from "./Verify";
import { mockFetch, refuse, renderWithProviders, useGerman } from "../test/render";

/* The two pages a link in a mail leads to: a new password and the confirmed
   address. Neither may tell whether an account belongs to an address. */

beforeEach(() => {
  useGerman();
  // The mail is written in the language of the page, which here is a choice made earlier.
  merkeSprache("de");
});

describe("Reset the password", () => {
  it("answers a request the same way whether or not there is an account", async () => {
    const { sent } = mockFetch({ "POST /api/v1/public/password-reset": { ok: true } });
    renderWithProviders(<Reset />, { route: "/reset" });
    fireEvent.change(screen.getByLabelText("E-Mail-Adresse"), { target: { value: "ada@example.org" } });
    fireEvent.click(screen.getByRole("button", { name: "Link schicken" }));
    expect(await screen.findByText(/^Gehört zu dieser Adresse ein Konto/)).toBeInTheDocument();
    expect(sent).toEqual([
      { method: "POST", path: "/public/password-reset", body: { email: "ada@example.org", lang: "de" } },
    ]);
  });

  it("says when the installation cannot send mail, and keeps the address", async () => {
    mockFetch({ "POST /api/v1/public/password-reset": refuse(503, "mail delivery is not set up") });
    renderWithProviders(<Reset />, { route: "/reset" });
    fireEvent.change(screen.getByLabelText("E-Mail-Adresse"), { target: { value: "ada@example.org" } });
    fireEvent.click(screen.getByRole("button", { name: "Link schicken" }));
    expect(await screen.findByText("mail delivery is not set up")).toBeInTheDocument();
    expect(screen.getByLabelText("E-Mail-Adresse")).toHaveValue("ada@example.org");
  });

  it("sets the new password with the token from the link", async () => {
    const { sent } = mockFetch({ "POST /api/v1/public/password-reset/confirm": { ok: true, email: "ada@example.org" } });
    renderWithProviders(<Reset />, { route: "/reset?token=t0k3n" });
    const field = screen.getByLabelText("Neues Passwort");
    expect(field).toHaveAttribute("type", "password");
    fireEvent.change(field, { target: { value: "long-enough" } });
    fireEvent.click(screen.getByRole("button", { name: "Passwort speichern" }));
    expect(await screen.findByText("Passwort geändert")).toBeInTheDocument();
    expect(screen.queryByLabelText("Neues Passwort")).toBeNull();
    expect(sent[0].body).toEqual({ token: "t0k3n", password: "long-enough" });
  });

  it("does not claim a change when the link was used before", async () => {
    mockFetch({ "POST /api/v1/public/password-reset/confirm": refuse(410, "link expired") });
    renderWithProviders(<Reset />, { route: "/reset?token=used" });
    fireEvent.change(screen.getByLabelText("Neues Passwort"), { target: { value: "long-enough" } });
    fireEvent.click(screen.getByRole("button", { name: "Passwort speichern" }));
    expect(await screen.findByText("link expired")).toBeInTheDocument();
    expect(screen.queryByText("Passwort geändert")).toBeNull();
  });
});

describe("Confirm the address", () => {
  it("confirms on opening the link, once, and hands over the session", async () => {
    const onLogin = vi.fn();
    const { sent } = mockFetch({ "POST /api/v1/public/verify": { ok: true, email: "ada@example.org" } });
    renderWithProviders(<Verify onLogin={onLogin} />, { route: "/verify?token=t0k3n" });
    expect(await screen.findByText("Adresse bestätigt")).toBeInTheDocument();
    expect(onLogin).toHaveBeenCalledOnce();
    expect(sent).toEqual([{ method: "POST", path: "/public/verify", body: { token: "t0k3n" } }]);
  });

  it("offers a new link for one that has run out, and answers alike when that fails", async () => {
    const onLogin = vi.fn();
    const { sent } = mockFetch({
      "POST /api/v1/public/verify/resend": refuse(404, "no such account"),
      "POST /api/v1/public/verify": refuse(410, "link expired"),
    });
    renderWithProviders(<Verify onLogin={onLogin} />, { route: "/verify?token=used" });
    fireEvent.change(await screen.findByLabelText("E-Mail-Adresse"), { target: { value: " ada@example.org" } });
    fireEvent.click(screen.getByRole("button", { name: "Neuen Link schicken" }));
    expect(await screen.findByRole("status")).toHaveTextContent("Gehört zu dieser Adresse ein unbestätigtes Konto");
    expect(screen.queryByText(/no such account/)).toBeNull();
    expect(sent.at(-1)?.body).toEqual({ email: "ada@example.org", lang: "de" });
    expect(onLogin).not.toHaveBeenCalled();
  });

  it("asks the server nothing when the link lost its token", async () => {
    const { sent } = mockFetch({});
    renderWithProviders(<Verify onLogin={() => {}} />, { route: "/verify" });
    await waitFor(() => expect(screen.getByText("Dieser Link gilt nicht mehr")).toBeInTheDocument());
    expect(sent).toEqual([]);
  });
});
