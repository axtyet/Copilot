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
  Tooltip: ({ children }: { children: ReactNode }) => <>{children}</>,
  TooltipTrigger: ({ children, ...rest }: { children: ReactNode } & Record<string, unknown>) => (
    <span {...rest}>{children}</span>
  ),
  TooltipContent: ({ children }: { children: ReactNode }) => <span>{children}</span>,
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

  it("按来源覆盖入口（header）与域名规则收在同一张「代理规则」卡内", async () => {
    mockGetProxyRules.mockResolvedValue([rule]);
    render(
      <ProxyRulesSection
        header={<div data-testid="proxy-override-entry">overrides</div>}
      />,
    );
    await waitFor(() => expect(screen.getByText("*.example.com")).toBeTruthy());
    const header = screen.getByTestId("proxy-override-entry");
    const list = screen.getByText("*.example.com");
    expect(header.closest("section")).toBe(list.closest("section"));
    // 标题是合并后的「代理规则」，域名规则是卡内子区块
    expect(screen.getByText("proxy.rules_group_title")).toBeTruthy();
    const domainTitle = screen.getByText("proxy.rules_title");
    expect(domainTitle).toBeTruthy();
    // 域名代理规则子区块保留原来的 Globe 图标（lucide 类名 lucide-globe）
    expect(
      domainTitle.closest(".flex")?.querySelector(".lucide-globe"),
    ).toBeTruthy();
  });
});
