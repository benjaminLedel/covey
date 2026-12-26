import { beforeEach, describe, expect, it } from "vitest";
import { fireEvent, screen, waitFor } from "@testing-library/react";
import Mail from "./Mail";
import { mockFetch, refuse, renderWithProviders, useGerman } from "../../test/render";

beforeEach(() => useGerman());

const setting = (key: string, value: string, extra = {}) => ({ key, value, set: value !== "", ...extra });
const stored = [
  setting("mail.smtp_host", "mail.example.org"),
  setting("mail.smtp_port", "587"),
  setting("mail.security", "starttls"),
  setting("mail.smtp_password", "", { set: true }),
  setting("mail.from", "no-reply@example.org"),
];

describe("Mail delivery", () => {
  it("saves only what changed and tests only what is stored", async () => {
    let settings = stored;
    const { sent } = mockFetch({
      "/api/v1/platform/settings": () => settings,
      "PUT /api/v1/platform/settings/mail.smtp_port": () => {
        settings = stored.map((s) => (s.key === "mail.smtp_port" ? { ...s, value: "465" } : s));
        return {};
      },
      "PUT /api/v1/platform/settings/mail.smtp_password": {},
      "POST /api/v1/platform/mail/test": { ok: true, to: "ada@example.org" },
    });
    renderWithProviders(<Mail />);
    const port = await screen.findByDisplayValue("587");
    const save = screen.getByRole("button", { name: "Speichern" });
    const test = screen.getByRole("button", { name: "Testmail senden" });
    expect(save).toBeDisabled();
    expect(test).toBeEnabled();

    fireEvent.change(port, { target: { value: "465" } });
    fireEvent.change(screen.getByPlaceholderText(/^hinterlegt/), { target: { value: "new-secret" } });
    expect(test).toBeDisabled();
    fireEvent.click(save);
    await waitFor(() => expect(test).toBeEnabled());
    expect(sent.map((s) => [s.path, s.body])).toEqual([
      ["/platform/settings/mail.smtp_port", { value: "465" }],
      ["/platform/settings/mail.smtp_password", { value: "new-secret" }],
    ]);
    // The password does not stay in the form once it is stored.
    expect(screen.getByPlaceholderText(/^hinterlegt/)).toHaveValue("");

    fireEvent.click(test);
    expect(await screen.findByText("Angekommen: gesendet an ada@example.org.")).toBeInTheDocument();
  });

  it("shows the mail server's own words when the test fails", async () => {
    mockFetch({
      "/api/v1/platform/settings": stored,
      "POST /api/v1/platform/mail/test": refuse(502, "535 5.7.8 authentication failed"),
    });
    renderWithProviders(<Mail />);
    await screen.findByDisplayValue("mail.example.org");
    fireEvent.click(screen.getByRole("button", { name: "Testmail senden" }));
    expect(await screen.findByText("535 5.7.8 authentication failed")).toBeInTheDocument();
  });

  it("does not offer a test without a server, and tells how the last one went", async () => {
    let settings: unknown[] = [];
    mockFetch({ "/api/v1/platform/settings": () => settings });
    const first = renderWithProviders(<Mail />);
    expect(await screen.findByText(/^Noch nie geprüft/)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Testmail senden" })).toBeDisabled();
    first.unmount();
    settings = [...stored, setting("mail.last_test_at", "2026-01-02T10:00:00Z"), setting("mail.last_test_error", "connection refused")];
    renderWithProviders(<Mail />);
    expect(await screen.findByText(/fehlgeschlagen: connection refused/)).toBeInTheDocument();
  });
});
