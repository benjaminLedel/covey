import { describe, expect, it } from "vitest";
import { render, screen } from "@testing-library/react";
import { Refused } from "./Refused";

const call = (submittedAt: number, error: string | null = null, variables?: string) => ({ submittedAt, error: error && new Error(error), variables });

describe("A refused action", () => {
  it("is no longer reported once another action beside it worked", () => {
    const { rerender } = render(<Refused of={[call(0), call(5, "not yours")]} />);
    expect(screen.getByRole("alert")).toHaveTextContent("not yours");
    rerender(<Refused of={[call(9), call(5, "not yours")]} />);
    expect(screen.queryByRole("alert")).toBeNull();
  });

  it("is reported only in the row it was asked for", () => {
    const of = call(5, "not yours", "ada");
    render(<><div data-testid="ada"><Refused of={of} at={(v) => v === "ada"} /></div><div data-testid="grace"><Refused of={of} at={(v) => v === "grace"} /></div></>);
    expect(screen.getByTestId("ada")).toHaveTextContent("not yours");
    expect(screen.getByTestId("grace")).toBeEmptyDOMElement();
  });
});
