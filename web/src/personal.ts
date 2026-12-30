import { useQuery } from "@tanstack/react-query";
import { api, type Principal, type Workspace } from "./api";
import { inWorkspace } from "./places";

/* The personal workspace (#948): the same interface with what one person
 * needs of it. */

/** Whether the session is in a personal workspace, read from what /auth/me
 *  already answered. */
export function usePersonal(): boolean {
  const me = useQuery({ queryKey: ["me"], queryFn: () => api<Principal>("/auth/me"), enabled: false });
  return !!me.data && inWorkspace(me.data);
}

/** The allowance of the workspace the session is in. */
export function useWorkspace(me?: Principal) {
  return useQuery({
    queryKey: ["workspace"],
    queryFn: () => api<Workspace>("/me/workspace"),
    enabled: !me || inWorkspace(me),
    refetchInterval: 60_000,
    retry: false,
  });
}

/** How much of the month's amount is used, in whole percent. Everything but
 *  the operator's page speaks of a share, never of money. 100 only once
 *  nothing is left, and 1 as soon as anything is used. */
export function usedPercent({ limit_usd: limit, spent_usd: spent }: Workspace): number {
  if (limit <= 0 || spent <= 0) return 0;
  return spent >= limit ? 100 : Math.min(99, Math.max(1, Math.round((spent / limit) * 100)));
}
