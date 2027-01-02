import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import {
  cleanup,
  fireEvent,
  render,
  screen,
  waitFor,
} from "@testing-library/react";
import type { ReactNode } from "react";
import { AboutSettings } from "./AboutSettings";
import { ApiError } from "@/api";
import { useUpdateCheckStore } from "@/stores/update-check-store";
import { useSettingsModalStore } from "@/stores/settings-modal-store";
import type { UpdateCheckResult } from "@/types/settings";

const mocks = vi.hoisted(() => ({
  checkForUpdate: vi.fn(),
  setUpdateChannel: vi.fn(),
  applyUpdate: vi.fn(),
  cancelUpdate: vi.fn(),
  getUpdateStatus: vi.fn(),
}));

function idleStatus(overrides: Record<string, unknown> = {}) {
  return {
    state: "idle",
    progress: 0,
    downloadedBytes: 0,
    totalBytes: 0,
    targetVersion: "",
    error: "",
    updatedAt: "",
    ...overrides,
  };
}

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

vi.mock("@/api", async () => {
  const actual = await vi.importActual<typeof import("@/api")>("@/api");
  return {
    ...actual,
    checkForUpdate: mocks.checkForUpdate,
    setUpdateChannel: mocks.setUpdateChannel,
    applyUpdate: mocks.applyUpdate,
    cancelUpdate: mocks.cancelUpdate,
    getUpdateStatus: mocks.getUpdateStatus,
  };
});

// jsdom 不驱动 react-aria Tooltip / Popover 的悬浮 / 点击开合（关闭时不挂内容），
// 这里把三件套替身成恒渲染内联内容（与 ProxyRulesSection.test 同口径），
// 其余 HeroUI 组件保持真实实现。
vi.mock("@heroui/react", async () => {
  const actual = await vi.importActual<typeof import("@heroui/react")>(
    "@heroui/react",
  );
  return {
    ...actual,
    Tooltip: ({ children }: { children: ReactNode }) => <>{children}</>,
    TooltipTrigger: ({
      children,
      ...rest
    }: { children: ReactNode } & Record<string, unknown>) => (
      <span data-slot="tooltip-trigger" role="button" {...rest}>
        {children}
      </span>
    ),
    TooltipContent: ({ children }: { children: ReactNode }) => <span>{children}</span>,
    Popover: {
      Root: ({ children }: { children: ReactNode }) => <>{children}</>,
      Trigger: ({
        children,
        ...rest
      }: { children: ReactNode } & Record<string, unknown>) => (
        <span data-slot="popover-trigger" {...rest}>
          {children}
        </span>
      ),
      Content: ({ children }: { children: ReactNode }) => <span>{children}</span>,
    },
  };
});

function result(overrides: Partial<UpdateCheckResult> = {}): UpdateCheckResult {
  return {
    currentVersion: "1.4.0",
    latestVersion: "v1.5.0",
    hasUpdate: true,
    releaseName: "v1.5.0",
    releaseUrl: "https://github.com/example/krss/releases/tag/v1.5.0",
    publishedAt: "2026-12-01T10:00:00Z",
    releaseNotesHtml: "<h2>1.5.0</h2><ul><li>新功能</li></ul>",
    assets: [],
    releases: [
      {
        version: "v1.5.0",
        name: "v1.5.0",
        url: "https://github.com/example/krss/releases/tag/v1.5.0",
        publishedAt: "2026-12-01T10:00:00Z",
        notesHtml: "<h2>1.5.0</h2><ul><li>新功能</li></ul>",
        assets: [],
      },
    ],
    ...overrides,
  };
}

/** 点「查看更新内容」：弹窗已搬到 App 层，这里只验证开关被打开。 */
async function clickViewDetails() {
  const trigger = await screen.findByText("update.view_details");
  fireEvent.click(trigger);
}

describe("AboutSettings", () => {
  beforeEach(() => {
    mocks.checkForUpdate.mockReset();
    mocks.setUpdateChannel.mockReset();
    mocks.applyUpdate.mockReset();
    mocks.cancelUpdate.mockReset();
    mocks.getUpdateStatus.mockReset();
    mocks.getUpdateStatus.mockResolvedValue(idleStatus());
    mocks.applyUpdate.mockResolvedValue({ status: "started" });
    mocks.cancelUpdate.mockResolvedValue({ status: "cancelling" });
    mocks.setUpdateChannel.mockImplementation(
      async (channel: "stable" | "dev") => ({ channel }),
    );
    // store 是模块级单例：不重置的话上一个用例的结果/节流时间戳会漏到下一个用例，
    // 表现为「第一个用例过了，后面全部失败」。localStorage 里的设备级偏好也一并清掉。
    localStorage.clear();
    useUpdateCheckStore.getState().reset();
    useSettingsModalStore.setState({ open: false, initialTab: null });
  });

  afterEach(() => {
    cleanup();
    useUpdateCheckStore.getState().reset();
    useSettingsModalStore.setState({ open: false, initialTab: null });
  });

  it("挂载即自动检查一次", async () => {
    mocks.checkForUpdate.mockResolvedValue(result({ hasUpdate: false }));

    render(<AboutSettings />);

    await waitFor(() => expect(mocks.checkForUpdate).toHaveBeenCalledTimes(1));
  });

  it("有更新且可自更新时：版本行依次为 当前版本 → 箭头 → 最新版本 → 立即更新", async () => {
    mocks.checkForUpdate.mockResolvedValue(
      result({ canSelfUpdate: true, targetVersion: "1.5.0" }),
    );

    render(<AboutSettings />);

    expect(await screen.findByText("update.install_now")).toBeTruthy();
    const currentBadge = screen.getByText("v1.4.0");
    const latestBadge = screen.getByText("v1.5.0");
    const installButton = screen
      .getByText("update.install_now")
      .closest("button") as HTMLElement;
    // 顺序：当前版本徽标 → 箭头 → 最新版本徽标 → 立即更新按钮 → 上次检查，同一行容器内
    expect(
      currentBadge.compareDocumentPosition(latestBadge) &
        Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      latestBadge.compareDocumentPosition(installButton) &
        Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    const checkedAt = screen.getByText(/update\.checked_at/);
    expect(
      installButton.compareDocumentPosition(checkedAt) &
        Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    // 上次检查、查看更新内容、重新检查在同一行内
    const viewDetails = screen.getByText("update.view_details");
    const recheck = screen.getByText("update.recheck");
    expect(
      checkedAt.compareDocumentPosition(viewDetails) &
        Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      checkedAt.compareDocumentPosition(recheck) &
        Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(installButton).toBeTruthy();
    expect(screen.getByText("update.view_details")).toBeTruthy();
    // 关于页不再显示「可更新」字样与「在 GitHub 查看」入口
    expect(screen.queryByText("update.has_update_short")).toBeNull();
    expect(screen.queryByText("update.open_on_github")).toBeNull();
    // 最新版本号只出现在徽标里，提示行不再重复
    expect(screen.getAllByText("v1.5.0")).toHaveLength(1);
  });

  it("已是最新时展示已是最新，不出现安装入口", async () => {
    mocks.checkForUpdate.mockResolvedValue(result({ hasUpdate: false }));

    render(<AboutSettings />);

    await waitFor(() =>
      expect(screen.getByText("update.up_to_date_short")).toBeTruthy(),
    );
    expect(screen.queryByText("update.install_now")).toBeNull();
  });

  it("已是最新时版本号只在版本行出现一次", async () => {
    mocks.checkForUpdate.mockResolvedValue(
      result({ hasUpdate: false, currentVersion: "1.4.0", latestVersion: "v1.4.0" }),
    );

    render(<AboutSettings />);

    await waitFor(() =>
      expect(screen.getByText("update.up_to_date_short")).toBeTruthy(),
    );
    expect(screen.getAllByText("v1.4.0")).toHaveLength(1);
  });

  it("限流（429）给的是「稍后再试」而不是「连不上 GitHub」", async () => {
    mocks.checkForUpdate.mockRejectedValue(
      new ApiError("update check rate limited", 429),
    );

    render(<AboutSettings />);

    await waitFor(() =>
      expect(screen.getByText("update.check_failed")).toBeTruthy(),
    );
    expect(screen.getByText("update.check_rate_limited")).toBeTruthy();
    expect(screen.queryByText("update.check_failed_hint")).toBeNull();
  });

  it("限流带 resetAt 时提示预计恢复时间", async () => {
    mocks.checkForUpdate.mockRejectedValue(
      new ApiError(
        "update check rate limited",
        429,
        undefined,
        "2099-12-26T11:30:00Z",
      ),
    );

    render(<AboutSettings />);

    await waitFor(() =>
      expect(
        screen.getByText(/^update\.check_rate_limited_until\(.*time=/),
      ).toBeTruthy(),
    );
  });

  it("启动更新遇到限流（429）显示限流提示，不显示英文原始错误", async () => {
    mocks.checkForUpdate.mockResolvedValue(
      result({
        hasUpdate: true,
        latestVersion: "1.5.0",
        targetVersion: "1.5.0",
        canSelfUpdate: true,
      }),
    );
    mocks.applyUpdate.mockRejectedValue(
      new ApiError(
        "update check rate limited",
        429,
        undefined,
        "2099-12-26T11:30:00Z",
      ),
    );

    render(<AboutSettings />);
    fireEvent.click(await screen.findByText("update.install_now"));

    await waitFor(() =>
      expect(
        screen.getByText(/^update\.check_rate_limited_until\(.*time=/),
      ).toBeTruthy(),
    );
    expect(screen.queryByText(/install_start_failed/)).toBeNull();
  });

  it("Release 不存在（404）给的是配置方向", async () => {
    mocks.checkForUpdate.mockRejectedValue(
      new ApiError("update release not found", 404),
    );

    render(<AboutSettings />);

    await waitFor(() =>
      expect(screen.getByText("update.check_not_found")).toBeTruthy(),
    );
  });

  it("普通失败回落到通用提示", async () => {
    mocks.checkForUpdate.mockRejectedValue(new ApiError("boom", 502));

    render(<AboutSettings />);

    await waitFor(() =>
      expect(screen.getByText("update.check_failed_hint")).toBeTruthy(),
    );
  });

  it("版本号统一取后端上报值，不与前端构建期版本打架", async () => {
    mocks.checkForUpdate.mockResolvedValue(
      result({ currentVersion: "1.3.0", hasUpdate: true }),
    );

    render(<AboutSettings />);

    // 版本号只在版本行出现一次，品牌区与应用信息不再重复
    const occurrences = await screen.findAllByText("v1.3.0");
    expect(occurrences).toHaveLength(1);
    expect(screen.queryByText("1.3.0")).toBeNull();
    expect(screen.queryByText("v1.4.0")).toBeNull();
  });

  it("点「查看更新内容」只打开详情弹窗，不打开设置页", async () => {
    mocks.checkForUpdate.mockResolvedValue(result());

    render(<AboutSettings />);
    await clickViewDetails();

    expect(useUpdateCheckStore.getState().detailOpen).toBe(true);
    expect(useSettingsModalStore.getState().open).toBe(false);
  });

  it("重新检查进行中上次的可更新状态不消失（有更新是事实，不随 loading 变）", async () => {
    mocks.checkForUpdate.mockResolvedValueOnce(
      result({ canSelfUpdate: true, targetVersion: "1.5.0" }),
    );

    render(<AboutSettings />);
    expect(await screen.findByText("update.install_now")).toBeTruthy();

    // 第二次检查挂住不 resolve，模拟「正在检查」
    let release: (value: UpdateCheckResult) => void = () => {};
    mocks.checkForUpdate.mockReturnValueOnce(
      new Promise<UpdateCheckResult>((resolve) => {
        release = resolve;
      }),
    );

    fireEvent.click(screen.getByText("update.recheck"));

    // 期间反复采样，安装入口、最新版本徽标必须一直在，且不出现「可更新」文案
    for (let i = 0; i < 5; i += 1) {
      await new Promise((r) => setTimeout(r, 20));
      expect(screen.queryByText("update.install_now")).toBeTruthy();
      expect(screen.queryByText("update.has_update_short")).toBeNull();
      expect(screen.queryByText("v1.5.0")).toBeTruthy();
    }

    release(result({ canSelfUpdate: true, targetVersion: "1.5.0" }));
    await waitFor(() => expect(mocks.checkForUpdate).toHaveBeenCalledTimes(2));
    expect(screen.queryByText("update.install_now")).toBeTruthy();
  });

  it("重新检查失败时保留上次结果，同时给出失败提示", async () => {
    // 这是 hasUpdate 与 status 解耦后的既定行为：版本行说的是「上次查到的结果」，
    // 提示说的是「这次没查成」，两者并不矛盾。用测试把预期钉住。
    mocks.checkForUpdate.mockResolvedValueOnce(
      result({ canSelfUpdate: true, targetVersion: "1.5.0" }),
    );
    mocks.checkForUpdate.mockRejectedValueOnce(new ApiError("boom", 502));

    render(<AboutSettings />);
    expect(await screen.findByText("update.install_now")).toBeTruthy();

    fireEvent.click(screen.getByText("update.recheck"));

    await waitFor(() =>
      expect(screen.getByText("update.check_failed")).toBeTruthy(),
    );
    expect(screen.getByText("update.check_failed_hint")).toBeTruthy();
    expect(screen.queryByText("update.install_now")).toBeTruthy();
  });

  it("「自动检查更新」开关默认开，可关掉并写入 store", async () => {
    mocks.checkForUpdate.mockResolvedValue(result({ hasUpdate: false }));

    render(<AboutSettings />);

    const sw = await screen.findByRole("switch", { name: "update.auto_check" });
    expect(sw.getAttribute("aria-checked")).toBe("true");

    fireEvent.click(sw);

    await waitFor(() =>
      expect(useUpdateCheckStore.getState().autoCheckUpdate).toBe(false),
    );
  });

  it("关掉自动检查后进关于页不再自动检查（手动按钮不受影响）", async () => {
    useUpdateCheckStore.setState({ autoCheckUpdate: false });
    mocks.checkForUpdate.mockResolvedValue(result({ hasUpdate: false }));

    render(<AboutSettings />);

    await new Promise((r) => setTimeout(r, 20));
    expect(mocks.checkForUpdate).not.toHaveBeenCalled();
    // 手动「检查更新」按钮仍在
    expect(screen.getByText("update.check_now")).toBeTruthy();
  });

  it("已是最新时也能点开查看当前版本的更新内容", async () => {
    mocks.checkForUpdate.mockResolvedValue(result({ hasUpdate: false }));

    render(<AboutSettings />);

    await waitFor(() =>
      expect(screen.getByText("update.up_to_date_short")).toBeTruthy(),
    );
    // 已是最新：版本行的「查看更新内容」仍可打开详情弹窗
    fireEvent.click(screen.getByText("update.view_details"));

    expect(useUpdateCheckStore.getState().detailOpen).toBe(true);
  });

  it("被忽略的这一版不催更，但版本状态与安装入口仍保留", async () => {
    useUpdateCheckStore.setState({ ignoredVersion: "v1.5.0" });
    mocks.checkForUpdate.mockResolvedValue(
      result({ canSelfUpdate: true, targetVersion: "1.5.0" }),
    );

    render(<AboutSettings />);

    await waitFor(() =>
      expect(screen.getByText("update.install_now")).toBeTruthy(),
    );
    expect(screen.getByText("update.install_now")).toBeTruthy();
  });

  it("关掉自动检查后，即便手里已有可更新结果也不主动提醒，安装入口仍在", async () => {
    // 用户明确关掉「不再检查更新」后，不主动弹提醒；版本状态行仍照实显示，
    // 手动检查出更新时安装入口不能跟着消失。
    useUpdateCheckStore.setState({
      autoCheckUpdate: false,
      status: "success",
      result: result({ canSelfUpdate: true, targetVersion: "1.5.0" }),
    });

    render(<AboutSettings />);

    await new Promise((r) => setTimeout(r, 20));
    expect(mocks.checkForUpdate).not.toHaveBeenCalled();
    expect(screen.getByText("v1.5.0")).toBeTruthy();
    expect(screen.getByText("update.install_now")).toBeTruthy();
  });

  it("通道开关跟随检查结果，切换时 PUT 通道并强制重新检查", async () => {
    mocks.checkForUpdate
      .mockResolvedValueOnce(result({ hasUpdate: false, channel: "stable" }))
      .mockResolvedValueOnce(
        result({
          channel: "dev",
          hasUpdate: true,
          latestVersion: "1.4.7-dev.9+abc1234",
          targetVersion: "1.4.7-dev.9+abc1234",
          canSelfUpdate: true,
        }),
      );
    useUpdateCheckStore.setState({ result: null });

    render(<AboutSettings />);

    const radio = (label: string) =>
      screen.getByText(label).closest('[role="radio"]') as HTMLElement;

    await waitFor(() =>
      expect(radio("update.channel_stable").getAttribute("data-selected")).toBe(
        "true",
      ),
    );

    fireEvent.click(radio("update.channel_dev"));

    await waitFor(() =>
      expect(mocks.setUpdateChannel).toHaveBeenCalledWith("dev"),
    );
    await waitFor(() => expect(mocks.checkForUpdate).toHaveBeenCalledTimes(2));
    await waitFor(() =>
      expect(radio("update.channel_dev").getAttribute("data-selected")).toBe(
        "true",
      ),
    );
    expect(screen.getByText("update.install_now")).toBeTruthy();
  });

  it("检查失败时按后端已保存通道显示选中态，并展示开发通道专门提示", async () => {
    mocks.getUpdateStatus
      .mockResolvedValueOnce(idleStatus({ channel: "dev" }))
      .mockResolvedValue(idleStatus({ channel: "stable" }));
    mocks.checkForUpdate
      .mockRejectedValueOnce(new ApiError("release not found", 404))
      .mockResolvedValueOnce(result({ hasUpdate: false, channel: "stable" }));
    useUpdateCheckStore.setState({ result: null });

    render(<AboutSettings />);

    const radio = (label: string) =>
      screen.getByText(label).closest('[role="radio"]') as HTMLElement;

    await waitFor(() =>
      expect(radio("update.channel_dev").getAttribute("data-selected")).toBe(
        "true",
      ),
    );
    await waitFor(() =>
      expect(screen.getByText("update.check_not_found_dev")).toBeTruthy(),
    );
    expect(radio("update.channel_stable").getAttribute("data-selected")).not.toBe(
      "true",
    );
    expect(screen.queryByText("update.check_not_found")).toBeNull();

    // 之前 result 为空会把通道回落成 stable，导致点「稳定版」被当成已选中而忽略。
    fireEvent.click(radio("update.channel_stable"));

    await waitFor(() =>
      expect(mocks.setUpdateChannel).toHaveBeenCalledWith("stable"),
    );
    await waitFor(() => expect(mocks.checkForUpdate).toHaveBeenCalledTimes(2));
    await waitFor(() =>
      expect(radio("update.channel_stable").getAttribute("data-selected")).toBe(
        "true",
      ),
    );
  });

  it("可自更新时点立即更新：调用 apply、显示进度，轮询回来后刷新版本与结果", async () => {
    mocks.checkForUpdate
      .mockResolvedValueOnce(
        result({
          hasUpdate: true,
          latestVersion: "1.5.0",
          targetVersion: "1.5.0",
          canSelfUpdate: true,
          versionSource: "seed",
          currentCommit: "abc1234",
          currentBuiltAt: "2026-12-01T10:00:00Z",
        }),
      )
      .mockResolvedValueOnce(result({ hasUpdate: false, currentVersion: "1.5.0" }));
    mocks.getUpdateStatus
      .mockResolvedValueOnce(idleStatus())
      .mockResolvedValueOnce(
        idleStatus({
          state: "downloading",
          progress: 40,
          downloadedBytes: 40,
          totalBytes: 100,
          targetVersion: "1.5.0",
        }),
      )
      .mockResolvedValueOnce(
        idleStatus({
          state: "idle",
          progress: 100,
          targetVersion: "1.5.0",
          lastResult: {
            result: "ok",
            from: "1.4.0",
            to: "1.5.0",
            reason: "",
            backup: "",
            updatedAt: "",
          },
        }),
      );

    render(<AboutSettings />);

    expect(await screen.findByText("update.install_now")).toBeTruthy();
    // 版本来源、提交号都收进当前版本徽标的 Tooltip
    expect(screen.getByText(/abc1234/)).toBeTruthy();
    expect(screen.getByText(/update\.commit/)).toBeTruthy();
    expect(screen.getByText(/update\.version_source_seed/)).toBeTruthy();

    fireEvent.click(screen.getByText("update.install_now"));

    await waitFor(() =>
      expect(mocks.applyUpdate).toHaveBeenCalledWith({ useProxy: false }),
    );
    expect(await screen.findByText("update.progress_downloading")).toBeTruthy();
    expect(screen.getByText("update.progress_percent(percent=40)")).toBeTruthy();

    await waitFor(
      () => expect(screen.getByText("update.result_ok(to=1.5.0)")).toBeTruthy(),
      { timeout: 3000 },
    );
    expect(mocks.checkForUpdate).toHaveBeenCalledTimes(2);
  });

  it("版本来源、提交号与发版日期收进当前版本徽标的 Tooltip", async () => {
    mocks.checkForUpdate.mockResolvedValue(
      result({
        hasUpdate: false,
        currentVersion: "1.4.11",
        currentCommit: "9940320b1234567",
        currentBuiltAt: "2026-12-25T05:30:00Z",
        versionSource: "self",
      }),
    );

    render(<AboutSettings />);

    await screen.findByText("v1.4.11");
    // 版本来源 / 提交号 / 发版日期都在当前版本徽标的 Tooltip 里
    expect(screen.getByLabelText("update.version_info")).toBeTruthy();
    expect(screen.getByText(/update\.commit/)).toBeTruthy();
    expect(screen.getByText(/9940320/)).toBeTruthy();
    expect(screen.getByText(/update\.release_date/)).toBeTruthy();
    expect(screen.getByText(/update\.version_source_self/)).toBeTruthy();
    expect(screen.getByText("about.version")).toBeTruthy();
  });

  it("提交号与构建日期都为空（含纯空白）时不渲染触发器", async () => {
    mocks.checkForUpdate.mockResolvedValue(
      result({
        hasUpdate: false,
        currentVersion: "1.4.11",
        currentCommit: "   ",
        currentBuiltAt: "\t",
      }),
    );

    render(<AboutSettings />);

    await screen.findByText("v1.4.11");
    const badge = screen.getByText("v1.4.11");
    expect(badge.closest("[data-slot='tooltip-trigger']")).toBeNull();
    expect(badge.closest("[data-slot='popover-trigger']")).toBeNull();
    expect(screen.queryByText("update.commit")).toBeNull();
    expect(screen.queryByText("update.release_date")).toBeNull();
  });

  it("只有提交号：触发器在，发版日期行不出现", async () => {
    mocks.checkForUpdate.mockResolvedValue(
      result({
        hasUpdate: false,
        currentVersion: "1.4.11",
        currentCommit: "9940320b1234567",
        currentBuiltAt: "",
      }),
    );

    render(<AboutSettings />);

    await screen.findByText("v1.4.11");
    expect(screen.getByText(/9940320/)).toBeTruthy();
    expect(screen.queryByText(/update\.release_date/)).toBeNull();
  });

  it("只有发版日期：触发器在，提交号行不出现", async () => {
    mocks.checkForUpdate.mockResolvedValue(
      result({
        hasUpdate: false,
        currentVersion: "1.4.11",
        currentCommit: "",
        currentBuiltAt: "2026-12-25T05:30:00Z",
      }),
    );

    render(<AboutSettings />);

    await screen.findByText("v1.4.11");
    expect(screen.getByText(/update\.release_date/)).toBeTruthy();
    expect(screen.queryByText(/update\.commit/)).toBeNull();
  });

  it("不能自更新时保留 箭头→最新版本 与被拦原因，不给立即更新按钮", async () => {
    mocks.checkForUpdate.mockResolvedValue(
      result({
        hasUpdate: true,
        canSelfUpdate: false,
        blockedReason: "schema_too_new",
        targetVersion: "1.5.0",
      }),
    );

    render(<AboutSettings />);

    expect(
      await screen.findByText("update.blocked_schema_too_new"),
    ).toBeTruthy();
    expect(screen.queryByText("update.install_now")).toBeNull();
    // 箭头后的最新版本徽标仍在，顺序：当前版本 → 箭头 → 最新版本
    const currentBadge = screen.getByText("v1.4.0");
    const latestBadge = screen.getByText("v1.5.0");
    expect(
      currentBadge.compareDocumentPosition(latestBadge) &
        Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
  });

  it.each([
    ["1.5.0", "v1.5.0"],
    ["1.4.7-dev.9+abc1234", "v1.4.7-dev.9+abc1234"],
    ["vv1.5.0", "v1.5.0"],
    ["V1.5.0", "v1.5.0"],
  ])("最新版本号归一化：%s 显示为 %s", async (raw, expected) => {
    mocks.checkForUpdate.mockResolvedValue(
      result({
        hasUpdate: true,
        canSelfUpdate: true,
        latestVersion: raw,
        targetVersion: "",
      }),
    );

    render(<AboutSettings />);

    await screen.findByText(expected);
    expect(screen.getByText(expected)).toBeTruthy();
    expect(screen.queryByText(`v${expected}`)).toBeNull();
  });

  it("latestVersion 为空时回退 targetVersion 显示最新版本徽标", async () => {
    mocks.checkForUpdate.mockResolvedValue(
      result({
        hasUpdate: true,
        canSelfUpdate: true,
        latestVersion: "",
        targetVersion: "1.5.0",
      }),
    );

    render(<AboutSettings />);

    await screen.findByText("v1.5.0");
    expect(screen.getByText("v1.5.0")).toBeTruthy();
  });

  it("latestVersion 与 targetVersion 都为空：不渲染箭头与最新徽标，安装按钮仍在", async () => {
    mocks.checkForUpdate.mockResolvedValue(
      result({
        hasUpdate: true,
        canSelfUpdate: true,
        latestVersion: "",
        targetVersion: "",
      }),
    );

    render(<AboutSettings />);

    await screen.findByText("update.install_now");
    expect(screen.getByText("v1.4.0")).toBeTruthy();
    expect(screen.queryByText("v1.5.0")).toBeNull();
  });

  it("当前版本号自带 v 前缀时不出现 vv", async () => {
    mocks.checkForUpdate.mockResolvedValue(
      result({ hasUpdate: false, currentVersion: "v1.3.0" }),
    );

    render(<AboutSettings />);

    await screen.findByText("v1.3.0");
    expect(screen.queryByText("vv1.3.0")).toBeNull();
  });

  it("result 为 null：无版本徽标触发器，无箭头与最新徽标", async () => {
    // 挂住检查请求，保持 store 里的 result 为 null
    mocks.checkForUpdate.mockReturnValue(new Promise(() => {}));

    render(<AboutSettings />);
    await new Promise((r) => setTimeout(r, 20));

    expect(screen.queryByLabelText("update.version_info")).toBeNull();
    expect(screen.queryByText("update.commit")).toBeNull();
    expect(screen.queryByText("update.release_date")).toBeNull();
    // 仅保留当前版本兜底徽标，不出现箭头后的最新版本徽标。
    expect(screen.getAllByText(/^v\d+\.\d+\.\d+/)).toHaveLength(1);
  });

  it("触屏设备：版本徽标走 Popover 触发器，点开看到同样的提交号与日期", async () => {
    const originalMatchMedia = window.matchMedia;
    window.matchMedia = vi.fn((query: string) => ({
      matches: query === "(hover: none)" || query === "(pointer: coarse)",
      media: query,
      addEventListener: vi.fn(),
      removeEventListener: vi.fn(),
      addListener: vi.fn(),
      removeListener: vi.fn(),
    })) as unknown as typeof window.matchMedia;
    try {
      mocks.checkForUpdate.mockResolvedValue(
        result({
          hasUpdate: false,
          currentVersion: "1.4.11",
          currentCommit: "9940320b1234567",
          currentBuiltAt: "2026-12-25T05:30:00Z",
        }),
      );

      render(<AboutSettings />);
      await screen.findByText("v1.4.11");

      const popoverTrigger = screen.getByLabelText("update.version_info");
      expect(
        popoverTrigger.closest("[data-slot='popover-trigger']"),
      ).toBeTruthy();
      expect(popoverTrigger.closest("[data-slot='tooltip-trigger']")).toBeNull();
      expect(screen.getByText(/9940320/)).toBeTruthy();
      expect(screen.getByText(/update\.release_date/)).toBeTruthy();
      fireEvent.click(popoverTrigger);
    } finally {
      window.matchMedia = originalMatchMedia;
    }
  });

  it("稳定通道下当前是开发版且稳定版更旧：按已是最新处理，不提供切回稳定版/降级入口", async () => {
    mocks.checkForUpdate.mockResolvedValue(
      result({
        hasUpdate: false,
        channel: "stable",
        latestVersion: "v1.4.6",
        targetVersion: "1.4.6",
        canSelfUpdate: true,
        versionSource: "self",
        currentVersion: "1.4.7-dev.9+abc1234",
        currentAheadOfChannel: true,
      }),
    );

    render(<AboutSettings />);

    expect(await screen.findByText("update.up_to_date_short")).toBeTruthy();
    expect(screen.getByText("update.ahead_of_stable_hint")).toBeTruthy();
    expect(screen.queryByText("update.install_now")).toBeNull();
    expect(screen.queryByText("update.rollback")).toBeNull();
    expect(screen.queryByText("update.switch_to_stable")).toBeNull();
    expect(screen.queryByText("update.downgrade_short")).toBeNull();
    expect(mocks.applyUpdate).not.toHaveBeenCalled();
  });

  it("上次自动回滚结果显示原因与备份路径", async () => {
    mocks.getUpdateStatus.mockResolvedValue(
      idleStatus({
        lastResult: {
          result: "rolled_back",
          from: "1.4.0",
          to: "1.5.0",
          reason: "new version exited unexpectedly",
          backup: "/data/backups/krss-1.4.0-20261225.db",
          updatedAt: "",
        },
      }),
    );
    mocks.checkForUpdate.mockResolvedValue(result({ hasUpdate: false }));

    render(<AboutSettings />);

    expect(
      await screen.findByText(
        "update.result_rolled_back(from=1.4.0,to=1.5.0)",
      ),
    ).toBeTruthy();
    expect(screen.getByText("new version exited unexpectedly")).toBeTruthy();
    expect(
      screen.getByText(
        "update.result_backup(path=/data/backups/krss-1.4.0-20261225.db)",
      ),
    ).toBeTruthy();
  });

  it("开启「使用代理下载」后，立即更新携带 useProxy=true", async () => {
    mocks.getUpdateStatus.mockResolvedValue(
      idleStatus({ proxyAvailable: true }),
    );
    mocks.checkForUpdate.mockResolvedValue(
      result({ targetVersion: "1.5.0", canSelfUpdate: true }),
    );

    render(<AboutSettings />);

    const toggle = await screen.findByRole("switch", {
      name: "update.use_proxy",
    });
    expect((toggle as HTMLButtonElement).disabled).toBe(false);
    fireEvent.click(toggle);
    fireEvent.click(await screen.findByText("update.install_now"));

    await waitFor(() =>
      expect(mocks.applyUpdate).toHaveBeenCalledWith({ useProxy: true }),
    );
    expect(localStorage.getItem("krss-download-update-via-proxy")).toBe("1");
  });

  it("未启用全局代理时给出不可用提示，开关禁用且不会带 useProxy", async () => {
    localStorage.setItem("krss-download-update-via-proxy", "1");
    mocks.getUpdateStatus.mockResolvedValue(
      idleStatus({ proxyAvailable: false }),
    );
    mocks.checkForUpdate.mockResolvedValue(
      result({ targetVersion: "1.5.0", canSelfUpdate: true }),
    );

    render(<AboutSettings />);

    expect(await screen.findByText("update.proxy_unavailable")).toBeTruthy();
    const toggle = screen.getByRole("switch", { name: "update.use_proxy" });
    expect((toggle as HTMLButtonElement).disabled).toBe(true);
    // 代理不可用时仍按保存的偏好展示为勾选（禁用），但实际 apply 不会带 useProxy。
    expect(toggle.getAttribute("aria-checked")).toBe("true");

    fireEvent.click(screen.getByText("update.install_now"));
    await waitFor(() =>
      expect(mocks.applyUpdate).toHaveBeenCalledWith({ useProxy: false }),
    );
  });

  it("下载中可取消：调用取消接口，回到 idle 后给出已取消提示", async () => {
    let status = idleStatus({
      state: "downloading",
      progress: 10,
      downloadedBytes: 10,
      totalBytes: 100,
      targetVersion: "1.5.0",
    });
    mocks.getUpdateStatus.mockImplementation(async () => status);
    mocks.cancelUpdate.mockImplementation(async () => {
      status = idleStatus({ state: "idle" });
      return { status: "cancelling" };
    });
    mocks.checkForUpdate.mockResolvedValue(
      result({ targetVersion: "1.5.0", canSelfUpdate: true }),
    );

    render(<AboutSettings />);

    fireEvent.click(await screen.findByText("update.cancel_download"));
    await waitFor(() =>
      expect(mocks.cancelUpdate).toHaveBeenCalledTimes(1),
    );
    expect(await screen.findByText("update.cancelled_notice")).toBeTruthy();
    await waitFor(() =>
      expect(screen.queryByText("update.progress_downloading")).toBeNull(),
    );
  });

  it("已进入切换阶段时不提供取消按钮", async () => {
    mocks.getUpdateStatus.mockResolvedValue(
      idleStatus({ state: "switching", progress: 100, targetVersion: "1.5.0" }),
    );
    mocks.checkForUpdate.mockResolvedValue(
      result({ targetVersion: "1.5.0", canSelfUpdate: true }),
    );

    render(<AboutSettings />);

    expect(await screen.findByText("update.progress_switching")).toBeTruthy();
    expect(screen.queryByText("update.cancel_download")).toBeNull();
  });

  it.each(["verifying", "extracting", "backing_up"])(
    "%s 阶段不提供取消按钮（仅 downloading 可取消）",
    async (state) => {
      mocks.getUpdateStatus.mockResolvedValue(
        idleStatus({ state, progress: 100, targetVersion: "1.5.0" }),
      );
      mocks.checkForUpdate.mockResolvedValue(
        result({ targetVersion: "1.5.0", canSelfUpdate: true }),
      );

      render(<AboutSettings />);

      expect(
        await screen.findByText(`update.progress_${state}`),
      ).toBeTruthy();
      expect(screen.queryByText("update.cancel_download")).toBeNull();
    },
  );

  it("下载中可一键切代理重下：先取消、等退出 active、记偏好、带 useProxy 重下", async () => {
    let status = idleStatus({
      state: "downloading",
      progress: 10,
      downloadedBytes: 10,
      totalBytes: 100,
      targetVersion: "1.5.0",
      proxyAvailable: true,
    });
    const calls: string[] = [];
    mocks.getUpdateStatus.mockImplementation(async () => status);
    mocks.cancelUpdate.mockImplementation(async () => {
      calls.push("cancel");
      status = idleStatus({ state: "idle", proxyAvailable: true });
      return { status: "cancelling" };
    });
    mocks.applyUpdate.mockImplementation(
      async (opts: { useProxy?: boolean } = {}) => {
        calls.push(`apply:${opts.useProxy ? "proxy" : "direct"}`);
        status = idleStatus({
          state: "downloading",
          progress: 0,
          totalBytes: 100,
          targetVersion: "1.5.0",
          proxyAvailable: true,
        });
        return { status: "started" };
      },
    );
    mocks.checkForUpdate.mockResolvedValue(
      result({ targetVersion: "1.5.0", canSelfUpdate: true }),
    );

    render(<AboutSettings />);

    const retry = await screen.findByText("update.retry_via_proxy");
    expect(screen.getByText("update.cancel_download")).toBeTruthy();
    fireEvent.click(retry);

    await waitFor(() =>
      expect(mocks.applyUpdate).toHaveBeenCalledWith({ useProxy: true }),
    );
    expect(calls).toEqual(["cancel", "apply:proxy"]);
    expect(localStorage.getItem("krss-download-update-via-proxy")).toBe("1");
    await waitFor(() =>
      expect(screen.queryByText("update.retry_via_proxy")).toBeNull(),
    );
    expect(
      screen.getByRole("switch", { name: "update.use_proxy" }).getAttribute(
        "aria-checked",
      ),
    ).toBe("true");
  });

  it("已经在用代理下载 / 代理不可用时都不显示「使用代理重下」", async () => {
    localStorage.setItem("krss-download-update-via-proxy", "1");
    mocks.getUpdateStatus.mockResolvedValue(
      idleStatus({
        state: "downloading",
        progress: 10,
        totalBytes: 100,
        targetVersion: "1.5.0",
        proxyAvailable: true,
      }),
    );
    mocks.checkForUpdate.mockResolvedValue(
      result({ targetVersion: "1.5.0", canSelfUpdate: true }),
    );
    const first = render(<AboutSettings />);
    expect(await screen.findByText("update.cancel_download")).toBeTruthy();
    expect(screen.queryByText("update.retry_via_proxy")).toBeNull();
    first.unmount();

    localStorage.clear();
    mocks.getUpdateStatus.mockResolvedValue(
      idleStatus({
        state: "downloading",
        progress: 10,
        totalBytes: 100,
        targetVersion: "1.5.0",
        proxyAvailable: false,
      }),
    );
    render(<AboutSettings />);
    expect(await screen.findByText("update.cancel_download")).toBeTruthy();
    expect(screen.queryByText("update.retry_via_proxy")).toBeNull();
  });

  it("取消失败路径：翻译 cancel too late / no update in progress 与通用错误", async () => {
    mocks.getUpdateStatus.mockResolvedValue(
      idleStatus({
        state: "downloading",
        progress: 10,
        totalBytes: 100,
        targetVersion: "1.5.0",
        proxyAvailable: true,
      }),
    );
    mocks.checkForUpdate.mockResolvedValue(
      result({ targetVersion: "1.5.0", canSelfUpdate: true }),
    );
    mocks.cancelUpdate.mockRejectedValueOnce(new Error("update cancel too late"));
    mocks.cancelUpdate.mockRejectedValueOnce(new Error("no update in progress"));
    mocks.cancelUpdate.mockRejectedValueOnce(new Error("boom"));

    render(<AboutSettings />);

    const cancel = await screen.findByText("update.cancel_download");
    fireEvent.click(cancel);
    expect(await screen.findByText("update.cancel_too_late")).toBeTruthy();

    fireEvent.click(screen.getByText("update.cancel_download"));
    expect(await screen.findByText("update.cancel_none")).toBeTruthy();

    fireEvent.click(screen.getByText("update.cancel_download"));
    expect(
      await screen.findByText("update.cancel_failed: boom"),
    ).toBeTruthy();
  });

  it("重新检查会清掉已取消提示", async () => {
    let status = idleStatus({
      state: "downloading",
      progress: 10,
      totalBytes: 100,
      targetVersion: "1.5.0",
      proxyAvailable: true,
    });
    mocks.getUpdateStatus.mockImplementation(async () => status);
    mocks.cancelUpdate.mockImplementation(async () => {
      status = idleStatus({ state: "idle", proxyAvailable: true });
      return { status: "cancelling" };
    });
    mocks.checkForUpdate.mockResolvedValue(
      result({ targetVersion: "1.5.0", canSelfUpdate: true }),
    );

    render(<AboutSettings />);

    fireEvent.click(await screen.findByText("update.cancel_download"));
    expect(await screen.findByText("update.cancelled_notice")).toBeTruthy();

    fireEvent.click(screen.getByText("update.recheck"));
    await waitFor(() =>
      expect(screen.queryByText("update.cancelled_notice")).toBeNull(),
    );
  });

  it("窗口重新聚焦 / 页面可见时刷新状态，卸载后移除监听", async () => {
    mocks.checkForUpdate.mockResolvedValue(result());
    const { unmount } = render(<AboutSettings />);
    await waitFor(() =>
      expect(mocks.getUpdateStatus).toHaveBeenCalledTimes(1),
    );

    fireEvent(window, new Event("focus"));
    await waitFor(() =>
      expect(mocks.getUpdateStatus).toHaveBeenCalledTimes(2),
    );

    Object.defineProperty(document, "visibilityState", {
      configurable: true,
      value: "visible",
    });
    fireEvent(document, new Event("visibilitychange"));
    await waitFor(() =>
      expect(mocks.getUpdateStatus).toHaveBeenCalledTimes(3),
    );

    unmount();
    fireEvent(window, new Event("focus"));
    fireEvent(document, new Event("visibilitychange"));
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(mocks.getUpdateStatus).toHaveBeenCalledTimes(3);
  });
});
