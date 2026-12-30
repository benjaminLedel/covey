import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { api, del, post } from "./api";
import { useSwitchOrg } from "./components/OrgSwitcher";

/** An open invitation into an organisation (#1026). */
export type Invitation = {
  id: string;
  org_id: string;
  org_name: string;
  email: string;
  role: string;
  invited_by: string;
  created_at: string;
  expires_at: string;
};

/* The link is opened signed out as a rule, and signing in with Apple or Google
   leaves the page. The token waits in this tab until somebody is signed in. */
const KEY = "covey.invitation";
export const keepInvitation = (token: string) => sessionStorage.setItem(KEY, token);
export const keptInvitation = () => sessionStorage.getItem(KEY);
export const forgetInvitation = () => sessionStorage.removeItem(KEY);

export const showInvitation = (token: string) => post<Invitation>("/public/invitation", { token });

/** The invitations to one's own address. */
export function useMyInvitations() {
  return useQuery({ queryKey: ["invitations", "mine"], queryFn: () => api<Invitation[]>("/me/invitations"), staleTime: 60_000, retry: false });
}

/** Accepts and goes on in the organisation joined. */
export function useAcceptInvitation(onSwitched: () => void) {
  const switchOrg = useSwitchOrg(onSwitched);
  return useMutation({
    mutationFn: async (by: { token: string } | { id: string }) => {
      const { org_id } = await post<{ org_id: string }>("/me/invitations/accept", by);
      await switchOrg.mutateAsync(org_id);
    },
  });
}

export function useDeclineInvitation() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (id: string) => del(`/me/invitations/${id}`),
    onSettled: () => qc.invalidateQueries({ queryKey: ["invitations"] }),
  });
}
