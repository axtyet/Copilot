import { describe, expect, it } from "vitest";
import { normalizePluginErrorCode } from "./action-error-codes";

describe("normalizePluginErrorCode（结构化错误码归一）", () => {
  it("四个已知码原样返回", () => {
    expect(normalizePluginErrorCode("not_configured")).toBe("not_configured");
    expect(normalizePluginErrorCode("auth_expired")).toBe("auth_expired");
    expect(normalizePluginErrorCode("rate_limited")).toBe("rate_limited");
    expect(normalizePluginErrorCode("upstream_error")).toBe("upstream_error");
  });

  it("未知码 / 缺省 / 空串 / 非字符串一律回落 undefined（旧插件行为不变）", () => {
    expect(normalizePluginErrorCode("nope")).toBeUndefined();
    expect(normalizePluginErrorCode("")).toBeUndefined();
    expect(normalizePluginErrorCode(undefined)).toBeUndefined();
    expect(normalizePluginErrorCode(null)).toBeUndefined();
    expect(normalizePluginErrorCode(42)).toBeUndefined();
  });
});
