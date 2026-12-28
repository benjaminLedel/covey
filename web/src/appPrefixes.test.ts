import { expect, it } from "vitest";
import shell from "./AppShell.tsx?raw";
import { APP_ROUTE_PREFIXES } from "./public/routes";

/* A page the server does not know is a 404 for whoever opens or reloads its
   address, while every link inside the interface still works. */
it("every page of the interface is an address the server answers", () => {
  const pages = [...shell.matchAll(/<Route path="(\/[^/":*]+)/g)].map((m) => m[1]);
  expect(pages.length).toBeGreaterThan(20);
  expect([...new Set(pages)].filter((p) => !APP_ROUTE_PREFIXES.includes(p))).toEqual([]);
});
