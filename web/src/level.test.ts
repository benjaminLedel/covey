import { beforeEach, afterEach, describe, expect, it, vi } from "vitest";
import { getChatLevel, setChatLevel, setLevel, syncLevel } from "./level";
import type { Principal } from "./api";

const me = (v: Partial<Principal>) => ({ AccountID: "acc-1", ...v }) as Principal;

describe("the conversations' own level (#960)", () => {
  const sent: unknown[] = [];
  beforeEach(() => {
    localStorage.clear();
    sent.length = 0;
    vi.stubGlobal("fetch", vi.fn(async (_: string, init?: RequestInit) => {
      sent.push(JSON.parse(String(init?.body)));
      return new Response(null, { status: 204 });
    }));
  });
  afterEach(() => vi.unstubAllGlobals());

  it("counts on the technical level only, and is kept over a change of it", async () => {
    syncLevel(me({ Level: "tech", ChatLevel: "" }));
    expect(getChatLevel()).toBe("tech");
    setChatLevel("simple");
    expect(getChatLevel()).toBe("simple");
    setLevel("standard");
    expect(getChatLevel()).toBe("standard");
    setLevel("tech");
    expect(getChatLevel()).toBe("simple");
    expect(sent).toEqual([
      { level: "tech", chat: "simple" },
      { level: "standard", chat: "simple" },
      { level: "tech", chat: "simple" },
    ]);
  });

  it("follows the account", async () => {
    syncLevel(me({ Level: "tech", ChatLevel: "standard" }));
    expect(getChatLevel()).toBe("standard");
    syncLevel(me({ Level: "tech", ChatLevel: "" }));
    expect(getChatLevel()).toBe("tech");
  });
});
