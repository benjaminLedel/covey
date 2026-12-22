import { useQuery } from "@tanstack/react-query";
import { Navigate } from "react-router";
import { api, setupIsOpen, type Principal, type SetupState } from "../api";
import LevelScreen from "./LevelScreen";
import { maySetUp } from "./maySetUp";

/* What stands before the app while somebody has not chosen a level yet.
 *
 * Whoever may set the organisation up, and finds it not set up, goes to the
 * onboarding: it asks for the level in its first step. Everybody else — a
 * member, or an admin whose organisation is long running — gets the one
 * question and nothing more. */
export default function FirstRun({ me }: { me: Principal }) {
  const manage = maySetUp(me);
  const setup = useQuery({
    queryKey: ["setup"],
    queryFn: () => api<SetupState>("/setup/state"),
    enabled: manage,
    retry: false,
    staleTime: 60_000,
  });
  if (manage && setup.isLoading) return null;
  if (manage && setupIsOpen(setup.data)) return <Navigate to="/setup" replace />;
  return <LevelScreen />;
}
