import { describe, it, expect, vi } from "vitest";

vi.mock("@/api", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/api")>();
  return { ...actual, request: vi.fn() };
});

import { request } from "@/api";
import { installFromMarket } from "./api";

describe("plugins/api installFromMarket", () => {
  it("安装请求带上比后端总预算更长的 120s 超时，避免被默认 30s 先掐断", async () => {
    vi.mocked(request).mockResolvedValueOnce({ plugins: [] } as never);
    const source = "https://raw.githubusercontent.com/kue02/krss-plugins/main/registry.json";
    await installFromMarket("yyds", "1.0.0", source);
    expect(request).toHaveBeenCalledWith("/api/plugins/market/install", {
      method: "POST",
      body: JSON.stringify({ id: "yyds", version: "1.0.0", source }),
      timeoutMs: 120_000,
    });
  });
});
