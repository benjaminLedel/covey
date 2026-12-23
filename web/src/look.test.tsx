import { act, fireEvent, render, screen } from "@testing-library/react";
import { expect, it, vi } from "vitest";
import { BirdEditor } from "./components/BirdEditor";
import Gesicht, { federfarbe, vollerLook } from "./components/Gesicht";
import { learnLooks } from "./look";

/* The bird that was chosen (#888). The traits of the slugs are the ones the
   app and the server are held to (mobile/test/face_test.dart,
   internal/agents/look_test.go). */

it("draws the slug's bird until something is chosen", () => {
  expect(vollerLook("bea")).toEqual({ plumage: "violet", build: "broad", facing: "left" });
  expect(vollerLook("bea", { plumage: "teal" })).toEqual({ plumage: "teal", build: "broad", facing: "left" });
  expect(vollerLook("bea", { plumage: "neon" }).plumage).toBe("violet");
});

it("takes the look from any answer with agents, and lets it go again", () => {
  const { container } = render(<Gesicht schluessel="bea" />);
  const colour = () => container.querySelector(".tuft")!.getAttribute("fill");
  const before = colour();
  act(() => learnLooks([{ slug: "bea", runtime: "claude-code", look: { plumage: "teal" } }]));
  expect(colour()).not.toBe(before);
  expect(federfarbe("bea")).toBe(colour());
  act(() => learnLooks({ agent: { slug: "bea", runtime: "claude-code" } }));
  expect(colour()).toBe(before);
});

it("hands on the whole look when one part is chosen", () => {
  const onChange = vi.fn();
  render(<BirdEditor slug="bea" look={{}} onChange={onChange} />);
  fireEvent.click(screen.getAllByRole("radio")[1]);
  expect(onChange).toHaveBeenCalledWith({ plumage: "blue", build: "broad", facing: "left" });
});
