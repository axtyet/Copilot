import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import {
  cleanup,
  fireEvent,
  render,
  screen,
  waitFor,
} from "@testing-library/react";
import { MCPOutboundSection } from "./MCPOutboundSection";
import type { MCPOutboundStatus } from "@/types/mcp";

const mocks = vi.hoisted(() => ({
  getMCPOutbound: vi.fn(),
  updateMCPOutbound: vi.fn(),
  createMCPOutboundToken: vi.fn(),
  revokeMCPOutboundToken: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, unknown>) => {
      if (!params) return key;
      const extra = Object.entries(params)
        .map(([name, value]) => `${name}=${String(value)}`)
        .join(",");
      return `${key}(${extra})`;
    },
  }),
}));

vi.mock("@/api", () => ({
  getMCPOutbound: mocks.getMCPOutbound,
  updateMCPOutbound: mocks.updateMCPOutbound,
  createMCPOutboundToken: mocks.createMCPOutboundToken,
  revokeMCPOutboundToken: mocks.revokeMCPOutboundToken,
}));

function status(overrides: Partial<MCPOutboundStatus> = {}): MCPOutboundStatus {
  return {
    enabled: false,
    writeEnabled: false,
    tokenSet: false,
    endpoint: "/mcp",
    protocolVersion: "2025-06-18",
    toolCount: 4,
    resourceCount: 3,
    ...overrides,
  };
}

/** HeroUI 的 Switch（RAC）渲染成 `<input role="switch" type="checkbox">`，禁用就是原生 disabled */
function isSwitchDisabled(label: string): boolean {
  const el = screen.getByLabelText(label) as HTMLInputElement;
  return el.disabled === true || el.getAttribute("data-disabled") !== null;
}

/** 摘要行按钮：默认收起，先点开展开原有完整表单再操作控件 */
async function expandSection(): Promise<HTMLElement> {
  const head = await screen.findByRole("button", {
    name: /data_control\.mcp_outbound_summary|data_control\.mcp_loading|data_control\.mcp_outbound_summary_error/,
  });
  fireEvent.click(head);
  return head;
}

afterEach(cleanup);

beforeEach(() => {
  vi.clearAllMocks();
  mocks.getMCPOutbound.mockResolvedValue(status());
  mocks.updateMCPOutbound.mockImplementation(
    async (payload: { enabled: boolean; writeEnabled: boolean; baseUrl: string }) =>
      status(payload),
  );
});

describe("出向：Krss 作为 MCP 服务器（设置 → 数据控制）", () => {
  it("默认收起：摘要显示状态，原有控件不在 DOM", async () => {
    render(<MCPOutboundSection />);

    const head = await screen.findByRole("button", {
      name: /data_control\.mcp_outbound_summary_disabled/,
    });
    expect(head.getAttribute("aria-expanded")).toBe("false");
    expect(head.getAttribute("aria-controls")).toBe("mcp-outbound-body");

    // 表单控件未展开：端点、开关、地址输入都不在 DOM
    expect(screen.queryByText("/mcp")).toBeNull();
    expect(screen.queryByLabelText("data_control.mcp_enable")).toBeNull();
    expect(screen.queryByLabelText("data_control.mcp_base_url")).toBeNull();
  });

  it("aria-expanded 随展开/收起切换", async () => {
    render(<MCPOutboundSection />);
    const head = await expandSection();
    expect(head.getAttribute("aria-expanded")).toBe("true");
    expect(document.getElementById("mcp-outbound-body")).not.toBeNull();

    fireEvent.click(head);
    expect(head.getAttribute("aria-expanded")).toBe("false");
    expect(screen.queryByLabelText("data_control.mcp_enable")).toBeNull();
  });

  it("已开启 / 已关闭摘要分别带工具与资源计数", async () => {
    mocks.getMCPOutbound.mockResolvedValue(status({ enabled: true, toolCount: 4, resourceCount: 3 }));
    render(<MCPOutboundSection />);
    expect(
      await screen.findByText(
        "data_control.mcp_outbound_summary_enabled(tools=4,resources=3)",
      ),
    ).toBeTruthy();

    cleanup();
    mocks.getMCPOutbound.mockResolvedValue(status({ enabled: false, toolCount: 2, resourceCount: 7 }));
    render(<MCPOutboundSection />);
    expect(
      await screen.findByText(
        "data_control.mcp_outbound_summary_disabled(tools=2,resources=7)",
      ),
    ).toBeTruthy();
  });

  it("加载中：摘要显示加载中，展开后仍是加载态", async () => {
    mocks.getMCPOutbound.mockReturnValue(new Promise(() => {}));
    render(<MCPOutboundSection />);

    expect(await screen.findByText("data_control.mcp_loading")).toBeTruthy();

    const head = await expandSection();
    expect(head.getAttribute("aria-expanded")).toBe("true");
    // 摘要行 + 展开后的加载行各一份
    expect(
      screen.getAllByText("data_control.mcp_loading").length,
    ).toBeGreaterThanOrEqual(2);
  });

  it("加载失败：摘要提示失败，仍可点开看到错误原文", async () => {
    mocks.getMCPOutbound.mockRejectedValue(new Error("boom-outbound"));
    render(<MCPOutboundSection />);

    expect(
      await screen.findByText("data_control.mcp_outbound_summary_error"),
    ).toBeTruthy();

    const head = await expandSection();
    expect(head.getAttribute("aria-expanded")).toBe("true");
    expect(await screen.findByText("boom-outbound")).toBeTruthy();
  });

  it("收起再展开保留地址草稿", async () => {
    render(<MCPOutboundSection />);
    const head = await expandSection();

    const input = (await screen.findByLabelText(
      "data_control.mcp_base_url",
    )) as HTMLInputElement;
    fireEvent.change(input, {
      target: { value: "http://192.0.2.1:8082/" },
    });

    // 收起：输入框离开 DOM
    fireEvent.click(head);
    expect(screen.queryByLabelText("data_control.mcp_base_url")).toBeNull();

    // 再展开：草稿仍在，没被收起吞掉
    fireEvent.click(head);
    const reopened = screen.getByLabelText(
      "data_control.mcp_base_url",
    ) as HTMLInputElement;
    expect(reopened.value).toBe("http://192.0.2.1:8082/");
  });

  it("端点与协议版本只读展示，未生成 token 时给「生成长期 token」", async () => {
    render(<MCPOutboundSection />);
    await expandSection();

    expect(await screen.findByText("2025-06-18")).toBeTruthy();
    expect(screen.getByText("/mcp")).toBeTruthy();
    expect(
      screen.getByText("data_control.mcp_exposed_count(tools=4,resources=3)"),
    ).toBeTruthy();
    expect(screen.getByText("data_control.mcp_token_generate")).toBeTruthy();
    expect(screen.getByText("data_control.mcp_token_not_set")).toBeTruthy();
  });

  it("生成 Token 后明文常驻显示 + 可复制；时间本地化，不再显示 raw UTC", async () => {
    mocks.createMCPOutboundToken.mockResolvedValue({
      ...status({
        tokenSet: true,
        token: "krss_mcp_persistent_plaintext",
        tokenPrefix: "krss_mcp_ab12",
        tokenCreatedAt: "2026-09-18T10:00:00Z",
      }),
      token: "krss_mcp_persistent_plaintext",
    });

    render(<MCPOutboundSection />);
    await expandSection();
    await screen.findByText("data_control.mcp_token_generate");

    fireEvent.click(screen.getByText("data_control.mcp_token_generate"));

    // 明文常驻（不是一次性）：code 块 + 复制按钮，一次性警告没了
    expect(
      await screen.findByText("krss_mcp_persistent_plaintext"),
    ).toBeTruthy();
    expect(
      screen.queryByText("data_control.mcp_token_once_warning"),
    ).toBeNull();
    expect(
      screen.getAllByText("data_control.mcp_token_copy").length,
    ).toBeGreaterThanOrEqual(1);

    // 状态更新：前缀出现、raw UTC 不出现（本地化显示）、重新生成/撤销入口出现
    expect(screen.getByText("krss_mcp_ab12")).toBeTruthy();
    expect(screen.queryByText("2026-09-18T10:00:00Z")).toBeNull();
    expect(screen.queryByText("data_control.mcp_token_not_set")).toBeNull();
    expect(screen.getByText("data_control.mcp_token_regenerate")).toBeTruthy();
    expect(screen.getByText("data_control.mcp_token_revoke")).toBeTruthy();
  });

  it("存量哈希：明文不可回显，给重生成提示", async () => {
    mocks.getMCPOutbound.mockResolvedValue(
      status({
        tokenSet: true,
        tokenPrefix: "krss_mcp_ab12",
        tokenCreatedAt: "2026-09-18T10:00:00Z",
      }),
    );

    render(<MCPOutboundSection />);
    await expandSection();
    await screen.findByText("/mcp");

    expect(
      await screen.findByText("data_control.mcp_token_legacy_hint"),
    ).toBeTruthy();
    expect(screen.getByText("data_control.mcp_token_regenerate")).toBeTruthy();
  });

  it("开关即时落库：启用时把当前 writeEnabled 一起发出去", async () => {
    render(<MCPOutboundSection />);
    await expandSection();
    await screen.findByText("/mcp");

    fireEvent.click(screen.getByLabelText("data_control.mcp_enable"));

    await waitFor(() =>
      expect(mocks.updateMCPOutbound).toHaveBeenCalledWith({
        enabled: true,
        writeEnabled: false,
        baseUrl: "",
      }),
    );
  });

  it("未启用出向服务时「允许写操作」是禁用的（先启用再谈写）", async () => {
    render(<MCPOutboundSection />);
    await expandSection();
    await screen.findByText("/mcp");

    expect(isSwitchDisabled("data_control.mcp_allow_write")).toBe(true);

    fireEvent.click(screen.getByLabelText("data_control.mcp_enable"));
    await waitFor(() =>
      expect(isSwitchDisabled("data_control.mcp_allow_write")).toBe(false),
    );
  });

  it("客户端配置示例：没 Token 时占位符；有真 Token 直接填好（复制即用）", async () => {
    render(<MCPOutboundSection />);
    await expandSection();
    await screen.findByText("/mcp");

    // 还没 Token：示例里是占位符
    expect(screen.getByText(/Bearer <token>/)).toBeTruthy();
    expect(screen.getByText(/mcpServers/)).toBeTruthy();

    mocks.createMCPOutboundToken.mockResolvedValue({
      ...status({ tokenSet: true, token: "krss_mcp_real_token_in_example" }),
      token: "krss_mcp_real_token_in_example",
    });
    fireEvent.click(screen.getByText("data_control.mcp_token_generate"));

    // 有真 Token：示例里直接带真值，不用再手动换
    expect(
      await screen.findByText(/Bearer krss_mcp_real_token_in_example/),
    ).toBeTruthy();
    expect(screen.queryByText(/Bearer <token>/)).toBeNull();
  });

  it("对外访问地址：填了保存进库，示例用它拼地址", async () => {
    mocks.getMCPOutbound.mockResolvedValue(status());
    render(<MCPOutboundSection />);
    await expandSection();
    await screen.findByText("/mcp");

    const input = screen.getByLabelText(
      "data_control.mcp_base_url",
    ) as HTMLInputElement;
    fireEvent.change(input, {
      target: { value: "http://192.0.2.1:8082/" },
    });
    fireEvent.click(screen.getByText("actions.save"));

    await waitFor(() =>
      expect(mocks.updateMCPOutbound).toHaveBeenCalledWith({
        enabled: false,
        writeEnabled: false,
        baseUrl: "http://192.0.2.1:8082/",
      }),
    );
  });

  it("展开后按「服务状态 / 接入与令牌 / 客户端配置」三组组织，控件可读", async () => {
    render(<MCPOutboundSection />);
    await expandSection();
    await screen.findByText("/mcp");

    expect(screen.getByText("data_control.mcp_group_service")).toBeTruthy();
    expect(screen.getByText("data_control.mcp_group_access")).toBeTruthy();
    expect(screen.getByText("data_control.mcp_group_client")).toBeTruthy();
    expect(screen.getByText("data_control.mcp_client_config_copy")).toBeTruthy();
  });

  it("加载失败可点重试重新拉取状态", async () => {
    mocks.getMCPOutbound.mockRejectedValueOnce(new Error("boom-outbound"));
    render(<MCPOutboundSection />);
    await screen.findByText("data_control.mcp_outbound_summary_error");
    await expandSection();
    expect(await screen.findByText("boom-outbound")).toBeTruthy();

    fireEvent.click(screen.getByText("actions.retry"));
    await waitFor(() => expect(mocks.getMCPOutbound).toHaveBeenCalledTimes(2));
    expect(await screen.findByText("/mcp")).toBeTruthy();
  });

  it("对外访问地址：库里有值时示例优先用它，不用浏览器地址", async () => {
    mocks.getMCPOutbound.mockResolvedValue(
      status({ baseUrl: "http://192.0.2.1:8082" }),
    );
    render(<MCPOutboundSection />);
    await expandSection();
    await screen.findByText("/mcp");

    expect(document.body.textContent).toContain("http://192.0.2.1:8082/mcp");
    expect(document.body.textContent).not.toContain(
      `${window.location.host}/mcp`,
    );
  });
});
