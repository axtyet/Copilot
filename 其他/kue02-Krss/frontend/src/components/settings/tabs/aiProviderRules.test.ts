import { describe, expect, it } from "vitest";
import {
  canBeActiveProvider,
  nextActiveAfterProviderSave,
} from "./aiProviderRules";

describe("aiProviderRules", () => {
  it("typesafe 不能设为当前使用，普通提供商可以", () => {
    expect(canBeActiveProvider("typesafe")).toBe(false);
    expect(canBeActiveProvider("openai")).toBe(true);
    expect(canBeActiveProvider("compatible")).toBe(true);
  });

  it("新增 typesafe 提供商后 activeProviderId 保持不变", () => {
    expect(
      nextActiveAfterProviderSave(true, "typesafe", "provider-1", "p-old"),
    ).toBe("p-old");
  });

  it("新增普通提供商后设为当前使用", () => {
    expect(
      nextActiveAfterProviderSave(true, "openai", "provider-2", "p-old"),
    ).toBe("provider-2");
  });

  it("编辑现有提供商不改当前使用", () => {
    expect(
      nextActiveAfterProviderSave(false, "openai", "p1", "p1"),
    ).toBe("p1");
  });
});
