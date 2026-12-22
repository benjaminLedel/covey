import { createContext } from "react";

/* Where a link inside one of the agent's tabs leads that points to another
 * tab. The tabs are written for the agent page, where "?tab=…" does it; the
 * panel beside a conversation shows the same components and translates the
 * address into its own, so the link does not throw the reader out of the
 * conversation. */
export const AgentHref = createContext<(search: string) => string>((search) => search);
