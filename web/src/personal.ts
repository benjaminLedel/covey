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
