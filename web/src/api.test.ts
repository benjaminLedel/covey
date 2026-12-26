import { afterEach, describe, expect, it, vi } from "vitest";
import { api, ApiError, isNotFound, patch, post, setUnauthorizedHandler } from "./api";

/* The one door to the server: what an error becomes, and which one ends the
   session. Every screen relies on it. */

const answer = (body: BodyInit | null, init: ResponseInit) => {
  const fn = vi.fn(async (_url: string, _init?: RequestInit) => new Response(body, init));
  vi.stubGlobal("fetch", fn);
  return fn;
};

afterEach(() => setUnauthorizedHandler(null));

describe("api", () => {
  it("passes on the sentence the server gives with an error", async () => {
    answer(JSON.stringify({ error: "name already taken" }), { status: 409 });
    const err = await post("/orgs", {}).catch((e) => e);
    expect(err).toBeInstanceOf(ApiError);
    expect(err).toMatchObject({ status: 409, message: "name already taken" });
    expect(isNotFound(err)).toBe(false);
  });

  it("falls back to the status line when a proxy answers with a page instead of JSON", async () => {
    answer("<html>bad gateway</html>", { status: 502, statusText: "Bad Gateway" });
    await expect(api("/agents")).rejects.toMatchObject({ status: 502, message: "Bad Gateway" });
  });

  it("takes an answer without a body for a success", async () => {
    answer(null, { status: 204 });
    await expect(api("/agents/a1", { method: "DELETE" })).resolves.toBeUndefined();
  });

  it("ends the session on a 401, but not on the one a wrong password gets", async () => {
    const ended = vi.fn();
    setUnauthorizedHandler(ended);
    answer(JSON.stringify({ error: "invalid credentials" }), { status: 401 });
    await expect(post("/auth/login", { email: "ada@example.org", password: "x" })).rejects.toThrow();
    expect(ended).not.toHaveBeenCalled();
    await expect(api("/agents")).rejects.toThrow();
    expect(ended).toHaveBeenCalledOnce();
  });

  it("leaves the content type of an upload to the browser, which alone knows the boundary", async () => {
    const fetch = answer("{}", { status: 200 });
    const form = new FormData();
    form.set("text", "hello");
    await api("/upload", { method: "POST", body: form });
    expect(fetch.mock.calls[0][1]?.headers).not.toHaveProperty("Content-Type");
    await patch("/auth/me", { display_name: "Ada" });
    expect(fetch.mock.calls[1][1]?.headers).toHaveProperty("Content-Type", "application/json");
  });
});
