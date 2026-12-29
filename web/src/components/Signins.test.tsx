import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import DeleteAccount from "./DeleteAccount";
import Signins, { leave } from "./Signins";
import { mockFetch, refuse, renderWithProviders, useGerman } from "../test/render";

beforeEach(() => useGerman());

const mine = { offered: ["apple", "google"], connected: [{ provider: "apple", email: "x@privaterelay.appleid.com" }], password: false };

describe("Signing in with Apple and Google, in the account settings (#1017)", () => {
  it("connects one and says why the last one stays", async () => {
    const to = vi.spyOn(leave, "to").mockImplementation(() => {});
    mockFetch({
      "/api/v1/me/signins": mine,
      "POST /api/v1/me/signins/google": { url: "https://accounts.example.org/authorize" },
      "DELETE /api/v1/me/signins/apple": refuse(409, "this is the only way to sign in"),
    });
    renderWithProviders(<Signins />, { route: "/people/1?signin_error=signin_taken" });
    expect(await screen.findByText(/gehört zu einem anderen covey-Konto/)).toBeInTheDocument();
    fireEvent.click(within(screen.getByRole("group", { name: "Google" })).getByRole("button", { name: "Verbinden" }));
    await waitFor(() => expect(to).toHaveBeenCalledWith("https://accounts.example.org/authorize"));
    fireEvent.click(within(screen.getByRole("group", { name: "Apple" })).getByRole("button", { name: "Trennen" }));
    expect(await screen.findByText(/only way to sign in/)).toBeInTheDocument();
  });

  it("asks for no password where there is none", async () => {
    const { sent } = mockFetch({ "/api/v1/me/signins": mine, "POST /api/v1/me/account/delete": {} });
    const gone = vi.fn();
    renderWithProviders(<DeleteAccount onGone={gone} />);
    fireEvent.click(screen.getByRole("button", { name: "Konto löschen" }));
    expect(await screen.findByText(/hat kein Passwort/)).toBeInTheDocument();
    expect(screen.queryByLabelText("Dein Passwort")).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Konto endgültig löschen" }));
    await waitFor(() => expect(gone).toHaveBeenCalled());
    expect(sent).toHaveLength(1);
  });
});
