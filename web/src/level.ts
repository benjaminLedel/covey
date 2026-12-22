import { useSyncExternalStore } from "react";

/* How much of an agent's work a person wants to see (#864).
 *
 * Three levels, as the 2027 draft has them. They change what is shown, never
 * what somebody may do — access stays with the roles:
 *
 *   simple    the answers, questions and approvals; no steps, no engine
 *   standard  the steps of a piece of work can be unfolded
 *   tech      every step with its command, the terminal, the model, the files
 *             an agent is configured by
 *
 * The choice belongs to the person and the browser (localStorage), like the
 * language and the appearance. Until somebody chooses, it is "standard". */

export type Level = "simple" | "standard" | "tech";
export const LEVELS: Level[] = ["simple", "standard", "tech"];

const KEY = "covey.level";
const listeners = new Set<() => void>();

function read(): Level | null {
  try {
    const v = localStorage.getItem(KEY);
    return v === "simple" || v === "standard" || v === "tech" ? v : null;
  } catch {
    return null;
  }
}

/** The level in force: the chosen one, or "standard". */
export function getLevel(): Level {
  return read() ?? "standard";
}

/** Whether the person has chosen yet — the first sign-in asks once. */
export function levelChosen(): boolean {
  return read() !== null;
}

export function setLevel(level: Level) {
  try {
    localStorage.setItem(KEY, level);
  } catch {
    /* A browser without storage keeps the default. */
  }
  listeners.forEach((l) => l());
}

function subscribe(l: () => void) {
  listeners.add(l);
  const onStorage = (e: StorageEvent) => e.key === KEY && l();
  window.addEventListener("storage", onStorage);
  return () => {
    listeners.delete(l);
    window.removeEventListener("storage", onStorage);
  };
}

/** The level, re-rendering when it changes (here or in another tab). */
export function useLevel(): Level {
  return useSyncExternalStore(subscribe, getLevel, () => "standard" as Level);
}

/** Whether a level has been chosen, re-rendering when one is. */
export function useLevelChosen(): boolean {
  return useSyncExternalStore(subscribe, levelChosen, () => true);
}

/** At least this much detail? `atLevel("standard")` is false only on simple. */
export function atLevel(have: Level, need: Level): boolean {
  return LEVELS.indexOf(have) >= LEVELS.indexOf(need);
}
