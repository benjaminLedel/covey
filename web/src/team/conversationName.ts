import type { Conversation } from "../api";

/** The name a conversation goes by: its title, or the other member. */
export function gespraechName(c: Pick<Conversation, "kind" | "title" | "members">, meId: string) {
  if (c.kind === "group") return c.title || "…";
  const anderer = c.members.find((m) => !(m.kind === "human" && m.id === meId));
  return anderer?.name || "…";
}

/** Whether it is none with an agent alone: that one stands at the agent. */
export const unterLeuten = (c: Pick<Conversation, "kind" | "members">) =>
  c.kind === "group" || !c.members.some((m) => m.kind === "agent");
