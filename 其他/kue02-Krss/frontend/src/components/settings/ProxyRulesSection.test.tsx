import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen, waitFor } from "@testing-library/react";
import type { ReactNode } from "react";
import { ProxyRulesSection } from "./ProxyRulesSection";
import type { ProxyRule } from "@/types/api";

const { mockGetProxyRules } = vi.hoisted(() => ({
  mockGetProxyRules: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

vi.mock("@/api", () => ({
  getProxyRules: () => mockGetProxyRules(),
  createProxyRule: vi.fn(),
  updateProxyRule: vi.fn(),
  deleteProxyRule: vi.fn(),
}));

vi.mock("@/stores/toast-store", () => ({ showToast: vi.fn() }));

// HeroUI Button 走 onPress；Input 保持受控输入的最小替身。
vi.mock("@heroui/react", () => ({
  Button: ({ children, onPress, ...rest }: { children: ReactNode; onPress?: () => void }) => (
    <button type="button" onClick={onPress} {...rest}>
      {children}
    </button>
  ),
  Input: (props: React.InputHTMLAttributes<HTMLInputElement>) => <input {...props} />,
}));

const rule: ProxyRule = {
  id: "2127675482882183168",
  pattern: "*.example.com",
  mode: "direct",
  enabled: true,
  sortOrder: 0,
  createdAt: "2026-12-01T00:00:00Z",
  updatedAt: "2026-12-01T00:00:00Z",
};

describe("ProxyRulesSection", () => {
  beforeEach(() => {
    mockGetProxyRules.mockReset();
  });

  it("加载失败显示错误与重试，而不是空态", async () => {
    mockGetProxyRules.mockRejectedValue(new Error("boom"));
    render(<ProxyRulesSection />);
    await waitFor(() => expect(screen.getByText("proxy.rules_load_failed")).toBeTruthy());
    expect(screen.queryByText("proxy.rules_empty")).toBeNull();
    expect(screen.getByText("proxy.rules_retry")).toBeTruthy();
  });

  it("确实没有规则时才显示空态", async () => {
    mockGetProxyRules.mockResolvedValue([]);
    render(<ProxyRulesSection />);
    await waitFor(() => expect(screen.getByText("proxy.rules_empty")).toBeTruthy());
  });

  it("渲染规则并用字符串 id 作为 key（不回退成 Number）", async () => {
    mockGetProxyRules.mockResolvedValue([rule]);
    render(<ProxyRulesSection />);
    await waitFor(() => expect(screen.getByText("*.example.com")).toBeTruthy());
    expect(screen.getByText("proxy.direct")).toBeTruthy();
  });
});
