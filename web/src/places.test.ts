import { describe, expect, it } from "vitest";
import { areaGroups, areaOf, hidesAreas } from "./places";
import { testPrincipal } from "./test/render";

const paths = (...a: Parameters<typeof areaGroups>) => areaGroups(...a).flatMap((g) => g.areas.map((x) => x.to));

describe("the areas of the administration (#926)", () => {
  const admin = testPrincipal("org_admin");

  it("grow with the level of detail", () => {
    expect(paths(admin, "simple")).toEqual([
      "/guardrails", "/targets", "/voices", "/templates", "/administration/members", "/costs", "/administration",
    ]);
    expect(paths(admin, "standard")).toEqual(expect.arrayContaining(["/audit", "/secrets"]));
    expect(paths(admin, "standard")).not.toContain("/infrastructure");
    expect(paths(admin, "tech")).toEqual(expect.arrayContaining(["/infrastructure", "/requests", "/egress", "/administration/sign-in"]));
    expect(hidesAreas(admin, "simple")).toBe(true);
    expect(hidesAreas(admin, "tech")).toBe(false);
  });

  it("keep the one that is open, and never show one the seat may not enter", () => {
    expect(paths(admin, "simple", areaOf("/infrastructure/runners"))).toContain("/infrastructure");
    const member = testPrincipal("member");
    expect(paths(member, "tech")).not.toContain("/administration");
    expect(paths(member, "tech")).not.toContain("/requests");
  });

  it("tell a page inside another's address apart", () => {
    expect(areaOf("/administration/members")?.label).toBe("nav.members");
    expect(areaOf("/administration/usage")?.label).toBe("place.settings");
    expect(areaOf("/agents/1")).toBeUndefined();
  });
});
