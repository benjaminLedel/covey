import type { Principal } from "../api";

/** The roles the setup routes answer (manageRoles in internal/httpapi). */
export const maySetUp = (me: Principal) => me.Role === "org_admin" || me.Role === "agent_owner";
