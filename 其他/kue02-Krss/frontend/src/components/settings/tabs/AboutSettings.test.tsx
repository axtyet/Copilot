import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import {
  cleanup,
  fireEvent,
  render,
  screen,
  waitFor,
} from "@testing-library/react";
import { AboutSettings } from "./AboutSettings";
import { ApiError } from "@/api";
import { useUpdateCheckStore } from "@/stores/update-check-store";
import { useSettingsModalStore } from "@/stores/settings-modal-store";
import type { UpdateCheckResult } from "@/types/settings";

const mocks = vi.hoisted(() => ({
  checkForUpdate: vi.fn(),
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

vi.mock("@/api", async () => {
  const actual = await vi.importActual<typeof import("@/api")>("@/api");
  return {
    ...actual,
    checkForUpdate: mocks.checkForUpdate,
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

  it("有更新时展示提示条与最新版本", async () => {
    mocks.checkForUpdate.mockResolvedValue(result());

    render(<AboutSettings />);

    expect(await screen.findByText("update.available")).toBeTruthy();
    // 最新版本号只在「最新版本」行出现一次，横幅不再重复
    expect(screen.getAllByText("v1.5.0")).toHaveLength(1);
    expect(screen.getByText("update.view_details")).toBeTruthy();
  });

  it("已是最新时不展示提示条", async () => {
    mocks.checkForUpdate.mockResolvedValue(result({ hasUpdate: false }));

    render(<AboutSettings />);

    await waitFor(() =>
      expect(screen.getByText("update.up_to_date_short")).toBeTruthy(),
    );
    expect(screen.queryByText("update.available")).toBeNull();
  });

  it("已是最新时版本号只在当前版本行出现一次", async () => {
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
    expect(screen.queryByText("update.available")).toBeNull();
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

    // 版本号只在「当前版本」行出现一次，品牌区与应用信息不再重复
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

  it("重新检查进行中横幅不消失（有更新是事实，不随 loading 变）", async () => {
    mocks.checkForUpdate.mockResolvedValueOnce(result());

    render(<AboutSettings />);
    expect(await screen.findByText("update.available")).toBeTruthy();

    // 第二次检查挂住不 resolve，模拟「正在检查」
    let release: (value: UpdateCheckResult) => void = () => {};
    mocks.checkForUpdate.mockReturnValueOnce(
      new Promise<UpdateCheckResult>((resolve) => {
        release = resolve;
      }),
    );

    fireEvent.click(screen.getByText("update.recheck"));

    // 期间反复采样，横幅必须一直在
    for (let i = 0; i < 5; i += 1) {
      await new Promise((r) => setTimeout(r, 20));
      expect(screen.queryByText("update.available")).toBeTruthy();
    }

    release(result());
    await waitFor(() => expect(mocks.checkForUpdate).toHaveBeenCalledTimes(2));
    expect(screen.queryByText("update.available")).toBeTruthy();
  });

  it("重新检查失败时保留上次结果，同时给出失败提示", async () => {
    // 这是 hasUpdate 与 status 解耦后的既定行为：横幅说的是「上次查到的结果」，
    // 版本行说的是「这次没查成」，两者并不矛盾。用测试把预期钉住。
    mocks.checkForUpdate.mockResolvedValueOnce(result());
    mocks.checkForUpdate.mockRejectedValueOnce(new ApiError("boom", 502));

    render(<AboutSettings />);
    expect(await screen.findByText("update.available")).toBeTruthy();

    fireEvent.click(screen.getByText("update.recheck"));

    await waitFor(() =>
      expect(screen.getByText("update.check_failed")).toBeTruthy(),
    );
    expect(screen.getByText("update.check_failed_hint")).toBeTruthy();
    expect(screen.queryByText("update.available")).toBeTruthy();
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
    // 已是最新：顶部横幅没有入口，改用发布说明行的「查看更新内容」
    fireEvent.click(screen.getByText("update.view_details"));

    expect(useUpdateCheckStore.getState().detailOpen).toBe(true);
  });

  it("被忽略的这一版不再用顶部横幅催，但版本状态仍照实显示可更新", async () => {
    useUpdateCheckStore.setState({ ignoredVersion: "v1.5.0" });
    mocks.checkForUpdate.mockResolvedValue(result());

    render(<AboutSettings />);

    await waitFor(() =>
      expect(screen.getByText("update.has_update_short")).toBeTruthy(),
    );
    expect(screen.queryByText("update.available")).toBeNull();
  });

  it("关掉自动检查后，即便手里已有可更新结果也不用顶部横幅提醒", async () => {
    // 用户明确关掉「不再检查更新」后，横幅也不再打扰；版本状态行仍照实显示。
    useUpdateCheckStore.setState({
      autoCheckUpdate: false,
      status: "success",
      result: result(),
    });

    render(<AboutSettings />);

    await new Promise((r) => setTimeout(r, 20));
    expect(mocks.checkForUpdate).not.toHaveBeenCalled();
    expect(screen.queryByText("update.available")).toBeNull();
    expect(screen.getByText("update.has_update_short")).toBeTruthy();
  });
});
