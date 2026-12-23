import { istSystemAdmin, type Principal } from "./api";
import { atLevel, type Level } from "./level";

/* The places of the signed-in interface and of its administration (#926):
 * the apps' list (mobile/lib/admin/areas.dart), with the same names, groups
 * and the level of detail each one appears from. */

/** The views of a place; their names stand where a page's title stands. */
export const VIEWS = {
  team: [
    ["live", "/", "place.live"],
    ["list", "/agents", "place.list"],
    ["org", "/org", "place.org"],
  ],
  tasks: [
    ["tasks", "/tasks", "place.tasks"],
    ["flows", "/workflows", "place.flows"],
  ],
  knowledge: [
    ["pages", "/knowledge", "place.pages"],
    ["notes", "/team/notes", "mobile.notizen"],
    ["skills", "/skills", "place.skills"],
  ],
} as const;

export type Area = {
  to: string;
  icon: string;
  label: string;
  from?: Level;
  /** Who sees it. The server checks either way. */
  open?: (me: Principal) => boolean;
};

const orgAdmin = (me: Principal) => me.Role === "org_admin";
const security = (me: Principal) => orgAdmin(me) || me.Role === "security";

export const AREAS: { title: string; areas: Area[] }[] = [
  {
    title: "place.gRules",
    areas: [
      { to: "/guardrails", icon: "shield", label: "place.guardrails" },
      { to: "/egress", icon: "globe", label: "nav.egress", from: "tech" },
      { to: "/audit", icon: "clipboard", label: "nav.audit", from: "standard", open: (me) => security(me) || me.Role === "auditor" },
    ],
  },
  {
    title: "place.gTools",
    areas: [
      { to: "/targets", icon: "plug", label: "place.connections" },
      { to: "/secrets", icon: "key", label: "nav.secrets", from: "standard" },
      { to: "/voices", icon: "chat", label: "nav.voices" },
      { to: "/templates", icon: "copy", label: "nav.templates" },
    ],
  },
  {
    title: "place.gCompany",
    areas: [
      { to: "/administration/members", icon: "user", label: "nav.members", open: orgAdmin },
      { to: "/costs", icon: "chart", label: "nav.costs" },
      { to: "/administration", icon: "cog", label: "place.settings", open: orgAdmin },
    ],
  },
  {
    title: "place.gTechnology",
    areas: [
      { to: "/infrastructure", icon: "server", label: "place.machines", from: "tech" },
      { to: "/requests", icon: "exchange", label: "nav.requests", from: "tech", open: security },
      { to: "/administration/sign-in", icon: "lock", label: "place.signIn", from: "tech", open: orgAdmin },
      { to: "/administration/diagnostics", icon: "stethoscope", label: "place.diagnostics", from: "tech", open: orgAdmin },
    ],
  },
  {
    title: "place.gInstallation",
    areas: [{ to: "/platform", icon: "box", label: "nav.platform", from: "tech", open: istSystemAdmin }],
  },
];

const all = AREAS.flatMap((g) => g.areas);

/** The area an address belongs to: the longest one that leads to it. */
export const areaOf = (path: string): Area | undefined =>
  all.filter((a) => path === a.to || path.startsWith(a.to + "/")).sort((a, b) => b.to.length - a.to.length)[0];

/** The groups as this seat sees them, empty ones left out. The area one is
 *  in stays, whatever the level: a link may lead to one it would hide. */
export function areaGroups(me: Principal, level: Level, here?: Area) {
  return AREAS.map((g) => ({
    title: g.title,
    areas: g.areas.filter((a) => (a.open?.(me) ?? true) && (a === here || atLevel(level, a.from ?? "simple"))),
  })).filter((g) => g.areas.length > 0);
}

/** Whether a more detailed level would show this seat more. */
export const hidesAreas = (me: Principal, level: Level) =>
  all.some((a) => (a.open?.(me) ?? true) && !atLevel(level, a.from ?? "simple"));
