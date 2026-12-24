/* The topics of the help drawer and the pages they belong to. The texts are in
   the catalogues (help.topics), so that the app reads the same ones. */
const topics: { id: string; match: (path: string) => boolean }[] = [
  { id: "talk", match: (p) => p.startsWith("/team") },
  { id: "needed", match: (p) => p === "/" || p.startsWith("/inbox") || p.startsWith("/approvals") || p.startsWith("/improvements") },
  { id: "browser", match: () => false },
  { id: "regular", match: (p) => p.startsWith("/workflows") },
  { id: "hire", match: (p) => p === "/agents" || p.startsWith("/templates") },
  { id: "where", match: (p) => p.startsWith("/runners") },
  {
    id: "access",
    match: (p) => ["/secrets", "/egress", "/guardrails", "/targets", "/requests", "/agents/"].some((a) => p.startsWith(a)),
  },
  { id: "view", match: (p) => p.startsWith("/people") },
];

export const helpTopics = topics.map((t) => t.id);

export const topicForPath = (path: string): string => topics.find((t) => t.match(path))?.id ?? "talk";
