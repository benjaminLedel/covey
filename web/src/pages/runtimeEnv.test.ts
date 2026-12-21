import { describe, expect, it } from "vitest";
import { envToText, parseEnvText } from "./runtimeEnv";

describe("the seat environment as text", () => {
  it("reads assignments and skips blank lines and comments", () => {
    expect(parseEnvText("TZ=Europe/Berlin\n\n# a mirror\n MIRROR = https://mirror.example.org/?a=b ")).toEqual({
      TZ: "Europe/Berlin",
      MIRROR: "https://mirror.example.org/?a=b",
    });
  });

  it("keeps an empty value — it is not the same as an unset variable", () => {
    expect(parseEnvText("EMPTY=")).toEqual({ EMPTY: "" });
  });

  it("names the first line that is not an assignment", () => {
    expect(parseEnvText("TZ=UTC\njust a word")).toBe(2);
    expect(parseEnvText("=value")).toBe(1);
  });

  it("writes what it reads, sorted", () => {
    const text = envToText({ B: "2", A: "1" });
    expect(text).toBe("A=1\nB=2");
    expect(parseEnvText(text)).toEqual({ A: "1", B: "2" });
  });
});
