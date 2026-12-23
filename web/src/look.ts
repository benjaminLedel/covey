import { useSyncExternalStore } from "react";

/* What was chosen of an agent's bird (#888). A part that is missing comes from
 * the slug.
 *
 * The birds stand in some thirty places, and most of them know no more of the
 * agent than its slug. So the looks are kept here, by slug, filled from every
 * answer that carries agents (api.ts), and Gesicht reads them. */

export type Look = { plumage?: string; build?: string; facing?: string };

/* The names in the order they are drawn in — internal/agents/look.go. */
export const PLUMAGES = ["yellow", "blue", "green", "violet", "coral", "rose", "teal", "orange"] as const;
export const BUILDS = ["round", "egg", "broad", "tall"] as const;
export const FACINGS = ["right", "left"] as const;

let looks: Readonly<Record<string, Look>> = {};
const listeners = new Set<() => void>();

/* An agent is told by its engine: other things have a slug and a name too. */
type Seen = { slug?: unknown; runtime?: unknown; look?: Look };

/** Reads the looks out of an answer: a list of agents, one agent, or an object
 *  with either under `agent` or `agents`. */
export function learnLooks(body: unknown): void {
  let next: Record<string, Look> | null = null;
  const one = (a: Seen | null | undefined) => {
    if (!a || typeof a.slug !== "string" || typeof a.runtime !== "string") return;
    const known = looks[a.slug];
    if (JSON.stringify(known) === JSON.stringify(a.look)) return;
    next ??= { ...looks };
    if (a.look) next[a.slug] = a.look;
    else delete next[a.slug];
  };
  if (Array.isArray(body)) body.forEach(one);
  else if (body && typeof body === "object") {
    const o = body as Seen & { agent?: Seen; agents?: unknown };
    one(o);
    one(o.agent);
    if (Array.isArray(o.agents)) o.agents.forEach((a) => one(a as Seen));
  }
  if (!next) return;
  looks = next;
  listeners.forEach((f) => f());
}

export const lookOf = (slug: string): Look | undefined => looks[slug];

const subscribe = (f: () => void) => {
  listeners.add(f);
  return () => void listeners.delete(f);
};

export const useLook = (slug: string): Look | undefined => useSyncExternalStore(subscribe, () => looks[slug]);

/** Redraws whoever tints a place by an agent's plumage when a look changes. */
export const useLooks = () => useSyncExternalStore(subscribe, () => looks);
