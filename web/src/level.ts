import { useSyncExternalStore } from "react";
import { api, type Principal } from "./api";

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
 * The choice belongs to the account (#931): made once, it holds in every
 * browser and in the apps. The browser keeps a copy, so the first frame is
 * right and a choice made without a connection is not lost. Until somebody
 * chooses, it is "standard". */

export type Level = "simple" | "standard" | "tech";
export const LEVELS: Level[] = ["simple", "standard", "tech"];

const KEY = "covey.level";
/** Whose choice the copy is: a browser can be shared. */
const OWNER = "covey.level.account";
/** Set while the account does not have the browser's choice yet. */
const UNSENT = "covey.level.unsent";
/** The account signed in here, once /auth/me has answered. */
let account = "";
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
    localStorage.setItem(OWNER, account);
    localStorage.setItem(UNSENT, "1");
  } catch {
    /* A browser without storage keeps the default. */
  }
  listeners.forEach((l) => l());
  void send(level);
}

/** Hands the choice to the account. What fails goes with the next sync. */
async function send(level: Level) {
  try {
    await api("/auth/me/level", { method: "PUT", body: JSON.stringify({ level }) });
    if (read() === level) localStorage.removeItem(UNSENT);
  } catch {
    /* It stays marked. */
  }
}

/** Whether the copy here is this account's: one from before it was marked is
 * taken for theirs. */
function isTheirs(id: string): boolean {
  try {
    const owner = localStorage.getItem(OWNER);
    return !owner || owner === id;
  } catch {
    return true;
  }
}

/** Whether nobody has chosen yet, neither with the account nor here. */
export function asksForLevel(me: Principal): boolean {
  return !me.Level && !(levelChosen() && isTheirs(me.AccountID));
}

/** Brings browser and account together, on every answer of /auth/me: the
 * account's level applies here, unless a choice made here has not reached it. */
export function syncLevel(me: Principal) {
  account = me.AccountID;
  try {
    const here = isTheirs(account) ? read() : null;
    const unsent = localStorage.getItem(UNSENT) === "1";
    if (here && (unsent || !me.Level)) {
      localStorage.setItem(OWNER, account);
      void send(here);
      return;
    }
    localStorage.removeItem(UNSENT);
    if (me.Level) {
      localStorage.setItem(KEY, me.Level);
      localStorage.setItem(OWNER, account);
    } else {
      localStorage.removeItem(KEY);
      localStorage.removeItem(OWNER);
    }
  } catch {
    return;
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
