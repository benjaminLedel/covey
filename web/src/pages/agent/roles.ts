// Who may do what to the agent. One place, because the answer in every tab
// must be the same — before, the four lines stood at the top of a file with
// everything else and otherwise drifted apart into copies when splitting.
//
// Since FR-004 the server sends every agent with `access`: what this seat may
// do with THIS agent (meta < view < work < own). Where it is known it decides;
// without it (an older server, a list of something else) the org role does,
// as before. The server checks either way — this only decides what to offer.

export type AgentAccess = "meta" | "view" | "work" | "own";

const RANK: Record<string, number> = { meta: 1, view: 2, work: 3, own: 4 };

/** atLeast: the access reaches `need`. Unknown access counts as reaching. */
export const atLeast = (access: string | undefined, need: AgentAccess) =>
  access ? (RANK[access] ?? 0) >= RANK[need] : true;

const manages = (role: string) => role === "org_admin" || role === "agent_owner";

/** Change the agent: configuration, board, files. */
export const canManage = (role: string, access?: string) =>
  access ? access === "own" : manages(role);
/** Give it work: tasks, wake, answers. */
export const canWork = (role: string, access?: string) =>
  access ? atLeast(access, "work") : manages(role);
export const canKill = (role: string, access?: string) =>
  canManage(role, access) || role === "org_admin" || role === "security";
/** The organisation's secrets stay with org_admin and security; the owner of
 *  a private agent keeps that agent's own. */
export const canSecrets = (role: string, access?: string, visibility?: string) =>
  role === "org_admin" || role === "security" || (access === "own" && visibility === "private");
/** Store the logins it signs in with (#961). */
export const canLogins = (role: string, access?: string) =>
  canManage(role, access) || role === "org_admin" || role === "security";
/** Turn target systems on for the organisation and hand out its keys. Not
 *  canSecrets: the owner of a private agent has that agent's secrets only. */
export const canSetUpTargets = (role: string) => role === "org_admin" || role === "security";
// The workstation (the agent's home): its managers and security may read
// it — anyone investigating an agent must see what lies in it.
export const canFiles = (role: string, access?: string) =>
  canManage(role, access) || (role === "security" && atLeast(access, "view"));
// The work record (spec/21): it follows the recordings, not the cost figures.
// A sum says what was spent; a record says how someone worked — controlling
// therefore does not see it, the auditor does, read-only.
export const canRecord = (role: string, access?: string) =>
  canManage(role, access) ||
  ((role === "security" || role === "auditor" || role === "member") && atLeast(access, "view"));
