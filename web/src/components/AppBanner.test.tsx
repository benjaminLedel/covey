import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, screen } from "@testing-library/react";
import AppBanner, { appDevice } from "./AppBanner";
import { macDownload } from "./MobilePairing";
import ShellFoot from "./ShellFoot";
import { mockFetch, renderWithProviders, testPrincipal, useGerman } from "../test/render";

const IPHONE = "Mozilla/5.0 (iPhone; CPU iPhone OS 27_0 like Mac OS X)";
const ANDROID = "Mozilla/5.0 (Linux; Android 16; Pixel 10) AppleWebKit/537.36";
const MAC = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)";

const MENU_SEATS = [
  { org_id: "w", org_name: "Ada", role: "org_admin", personal: true },
  { org_id: "a", org_name: "Acme", role: "org_admin" },
  { org_id: "b", org_name: "Globex", role: "org_admin" },
];

describe("the person's menu (#951)", () => {
  it("lists the organisations and, by itself, one's own workspace", async () => {
    await useGerman();
    mockFetch({ "/api/v1/auth/memberships": MENU_SEATS });
    const { container } = renderWithProviders(<ShellFoot me={testPrincipal()} onLogout={() => {}} onHelp={() => {}} />);
    fireEvent.click(screen.getAllByRole("button")[0]);
    await screen.findByText("Acme");
    const rows = [...container.ownerDocument.querySelectorAll(".foot-menu > *")].map((e) => (e.className === "sep" ? "-" : e.textContent));
    const at = rows.indexOf("Persönlicher Workspace");
    expect(rows.slice(at - 3, at + 2)).toEqual(["Acme", "Globex", "-", "Persönlicher Workspace", "-"]);
    expect(rows.slice(at + 2)).toEqual(["Profil & Einstellungen", "covey-App", "Hilfe?", "-", "Abmelden"]);
  });
});

describe("the hint at the app (#951)", () => {
  beforeEach(() => {
    localStorage.clear();
    return useGerman();
  });
  afterEach(() => vi.restoreAllMocks());

  it("tells an iPad from a Mac and leaves the others alone", () => {
    expect(appDevice(IPHONE, 5)).toBe("ios");
    expect(appDevice(MAC, 5)).toBe("ios");
    expect(appDevice(MAC, 0)).toBe("mac");
    expect(appDevice("Mozilla/5.0 (Windows NT 10.0; Win64; x64)", 0)).toBeNull();
    expect(appDevice(ANDROID, 5)).toBe("android");
    expect(appDevice("Mozilla/5.0 (X11; Linux x86_64)", 0)).toBeNull();
  });

  it("leads a phone to the store and stays closed once closed", () => {
    vi.spyOn(navigator, "userAgent", "get").mockReturnValue(IPHONE);
    const { unmount } = renderWithProviders(<AppBanner />);
    expect(screen.getByRole("link", { name: "App installieren" })).toHaveAttribute(
      "href",
      "https://apps.apple.com/app/id6817223004",
    );
    fireEvent.click(screen.getByRole("button", { name: "Nicht mehr anzeigen" }));
    expect(screen.queryByRole("note")).not.toBeInTheDocument();
    unmount();
    renderWithProviders(<AppBanner />);
    expect(screen.queryByRole("note")).not.toBeInTheDocument();
  });

  it("leads an Android phone to Google Play", () => {
    vi.spyOn(navigator, "userAgent", "get").mockReturnValue(ANDROID);
    renderWithProviders(<AppBanner />);
    expect(screen.getByRole("link", { name: "App installieren" })).toHaveAttribute(
      "href",
      "https://play.google.com/store/apps/details?id=work.covey.covey_mobile",
    );
  });

  it("sends nobody to a Mac app that macOS would refuse to open", () => {
    const repo = "https://github.com/benjaminLedel/covey";
    expect(macDownload(repo, false)).toBeNull();
    expect(macDownload(repo, true)).toBe(`${repo}/releases/latest/download/covey-app_macos.zip`);
    expect(macDownload("https://git.example.org/team/covey", true)).toBeNull();
  });
});
