import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import type { ReactNode } from "react";
import type { QrPoll } from "./types";
import { QrLoginModal } from "./QrLoginModal";

const mocks = vi.hoisted(() => ({
  invokePluginAction: vi.fn(),
  savePluginCredential: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

// 把 HeroUI v3 Modal 的命名空间组件降级成普通 div（jsdom 里不跑真 portal / 动画）。
vi.mock("@heroui/react", () => {
  const Panel = ({ children }: { children?: ReactNode }) => <div>{children}</div>;
  const Backdrop = ({ children, isOpen }: { children?: ReactNode; isOpen?: boolean }) =>
    isOpen === false ? null : <div>{children}</div>;
  const Modal = Object.assign(Panel, {
    Backdrop,
    Container: Panel,
    Dialog: Panel,
    CloseTrigger: () => null,
  });
  return {
    Button: ({ children, onPress }: { children?: ReactNode; onPress?: () => void }) => (
      <button type="button" onClick={onPress}>
        {children}
      </button>
    ),
    Modal,
  };
});

vi.mock("./api", () => ({
  invokePluginAction: mocks.invokePluginAction,
  savePluginCredential: mocks.savePluginCredential,
}));

const POLL: QrPoll = { actionId: "login.poll", params: { qrcodeKey: "key-1" }, intervalMs: 1000 };
const CRED = "v";
const EXPECTED_SITE = "bilibili";

function renderModal(overrides: Partial<Parameters<typeof QrLoginModal>[0]> = {}) {
  const onClose = vi.fn();
  const onSuccess = vi.fn();
  const onRetry = vi.fn();
  const utils = render(
    <QrLoginModal
      pluginId="bilicomments"
      image="data:image/png;base64,AAAA"
      poll={POLL}
      onClose={onClose}
      onSuccess={onSuccess}
      onRetry={onRetry}
      {...overrides}
    />,
  );
  return { ...utils, onClose, onSuccess, onRetry };
}

/** 推进一拍轮询（interval=1000ms）并排空异步微任务链（含 savePluginCredential）。 */
async function advancePoll() {
  await act(async () => {
    await vi.advanceTimersByTimeAsync(1000);
  });
  await act(async () => {
    await Promise.resolve();
    await Promise.resolve();
    await Promise.resolve();
  });
}

beforeEach(() => {
  vi.useFakeTimers();
  vi.clearAllMocks();
  mocks.invokePluginAction.mockResolvedValue({});
  mocks.savePluginCredential.mockResolvedValue({});
});

afterEach(() => {
  cleanup();
  vi.useRealTimers();
});

describe("QrLoginModal（通用扫码弹窗 §4.4）", () => {
  it("轮询动作带 poll.params 透传给 invokePluginAction(surface=settings.section)", async () => {
    mocks.invokePluginAction.mockResolvedValue({ payload: { status: "not_scanned" } });
    renderModal();

    await advancePoll();

    expect(mocks.invokePluginAction).toHaveBeenCalledWith("bilicomments", "login.poll", {
      surface: "settings.section",
      selection: {},
      params: { qrcodeKey: "key-1" },
    });
    expect(screen.getByText("plugins.schema_qr_not_scanned")).toBeTruthy();
  });

  it("扫码成功且带 credentials：保存站点凭证并回调 onSuccess", async () => {
    mocks.invokePluginAction.mockResolvedValue({
      payload: { status: "success", credentials: { site: EXPECTED_SITE, values: { field1: CRED } } },
    });
    const { onSuccess } = renderModal();

    await advancePoll();

    expect(mocks.savePluginCredential).toHaveBeenCalledWith("bilicomments", EXPECTED_SITE, {
      field1: CRED,
    });
    expect(onSuccess).toHaveBeenCalledTimes(1);
    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(1);
  });

  it("外层没有 payload 时用 result 本身当 QrPollResult", async () => {
    mocks.invokePluginAction.mockResolvedValue({
      status: "success",
      credentials: { site: EXPECTED_SITE, values: { field1: CRED } },
    });
    const { onSuccess } = renderModal();

    await advancePoll();

    expect(mocks.savePluginCredential).toHaveBeenCalledWith("bilicomments", EXPECTED_SITE, {
      field1: CRED,
    });
    expect(onSuccess).toHaveBeenCalled();
  });

  it("过期状态：显示过期文案与刷新按钮，点刷新回调 onRetry 且停止轮询", async () => {
    mocks.invokePluginAction.mockResolvedValue({ payload: { status: "expired" } });
    const { onRetry } = renderModal();

    await advancePoll();

    expect(screen.getByText("plugins.schema_qr_expired")).toBeTruthy();
    fireEvent.click(screen.getByText("plugins.schema_qr_refresh"));
    expect(onRetry).toHaveBeenCalledTimes(1);
    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(1);
  });

  it("风控状态：显示文案与「打开安全验证」链接，不显示重试且继续轮询", async () => {
    mocks.invokePluginAction.mockResolvedValue({
      payload: { status: "risk_control", redirect: "https://www.zhihu.com/account/unhuman?x=1" },
    });
    renderModal();

    await advancePoll();

    expect(screen.getByText("plugins.schema_qr_risk_control")).toBeTruthy();
    expect(screen.getByRole("link", { name: "plugins.schema_qr_open_verify" }).getAttribute("href")).toBe(
      "https://www.zhihu.com/account/unhuman?x=1",
    );
    expect(screen.queryByText("plugins.schema_qr_retry")).toBeNull();
    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(1);

    // 风控不是终态：完成安全验证后继续轮询同一二维码。
    await advancePoll();
    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(2);
  });

  it("风控跳转是脚本协议时不渲染链接（K0 收口）", async () => {
    mocks.invokePluginAction.mockResolvedValue({
      payload: { status: "risk_control", redirect: "javascript:alert(1)" },
    });
    renderModal();

    await advancePoll();

    expect(screen.getByText("plugins.schema_qr_risk_control")).toBeTruthy();
    expect(screen.queryByRole("link", { name: "plugins.schema_qr_open_verify" })).toBeNull();
  });

  it("二维码图片不是宿主相对路径 / data:image 时不渲染 <img>（K0 收口）", () => {
    const { container } = renderModal({ image: "javascript:alert(1)" });
    expect(container.querySelector("img")).toBeNull();
  });

  it("statusMap 把插件原始状态词归一成宿主状态枚举", async () => {
    mocks.invokePluginAction.mockResolvedValue({ payload: { status: "waiting" } });
    renderModal({ statusMap: { waiting: "not_scanned" } });

    await advancePoll();

    expect(screen.getByText("plugins.schema_qr_not_scanned")).toBeTruthy();
  });

  it("单次轮询失败不判错；连续 5 次才显示 error", async () => {
    mocks.invokePluginAction.mockRejectedValue(new Error("boom"));
    renderModal();

    for (let i = 0; i < 4; i += 1) await advancePoll();
    expect(screen.queryByText("plugins.schema_qr_error")).toBeNull();

    await advancePoll();
    expect(screen.getByText("plugins.schema_qr_error")).toBeTruthy();
  });

  it("关闭时停止轮询（卸载后不再调用动作）", async () => {
    mocks.invokePluginAction.mockResolvedValue({ payload: { status: "not_scanned" } });
    const { unmount } = renderModal();

    await advancePoll();
    const callsAfterFirst = mocks.invokePluginAction.mock.calls.length;

    unmount();
    await act(async () => {
      await vi.advanceTimersByTimeAsync(5000);
    });
    expect(mocks.invokePluginAction.mock.calls.length).toBe(callsAfterFirst);
  });
});
