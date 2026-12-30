import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import type { ReactNode } from "react";
import type { QrPoll } from "./types";
import { QrLoginModal } from "./QrLoginModal";

const mocks = vi.hoisted(() => ({
  invokePluginAction: vi.fn(),
  savePluginCredential: vi.fn(),
  createPluginLoginVerifySession: vi.fn(),
  resumePluginLoginVerify: vi.fn(),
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
  createPluginLoginVerifySession: mocks.createPluginLoginVerifySession,
  resumePluginLoginVerify: mocks.resumePluginLoginVerify,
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
  mocks.createPluginLoginVerifySession.mockResolvedValue({
    token: "tok-1",
    url: "/api/plugin-login-verify/tok-1",
    expiresAt: "2027-01-01T00:00:00Z",
  });
  mocks.resumePluginLoginVerify.mockResolvedValue({});
});

async function drain() {
  await act(async () => {
    await Promise.resolve();
    await Promise.resolve();
    await Promise.resolve();
    await Promise.resolve();
  });
}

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

  it("风控带 verify：暂停轮询、创建内嵌验证会话并渲染 sandbox iframe（不打开新标签页）", async () => {
    mocks.invokePluginAction.mockResolvedValue({
      payload: {
        status: "risk_control",
        message: "触发风控，请完成安全验证后继续扫码",
        verify: {
          actionId: "login.verify",
          resumeActionId: "login.resume",
          params: { qrcodeKey: "key-1" },
          origin: "https://www.zhihu.com",
          entryPath: "/account/unhuman?type=S6E3V1",
          allowedOrigins: ["https://captcha.zhihu.com"],
          allowedPathPrefixes: ["/account/", "/api/"],
          successTexts: ["验证成功"],
        },
      },
    });
    renderModal();

    await advancePoll();
    await drain();

    expect(mocks.createPluginLoginVerifySession).toHaveBeenCalledWith("bilicomments", {
      actionId: "login.verify",
      resumeActionId: "login.resume",
      params: { qrcodeKey: "key-1" },
      origin: "https://www.zhihu.com",
      entryPath: "/account/unhuman?type=S6E3V1",
      allowedOrigins: ["https://captcha.zhihu.com"],
      allowedPathPrefixes: ["/account/", "/api/"],
      successTexts: ["验证成功"],
      lang: "zh",
    });
    const frame = document.querySelector("iframe");
    expect(frame).toBeTruthy();
    expect(frame?.getAttribute("src")).toBe("/api/plugin-login-verify/tok-1");
    const sandbox = frame?.getAttribute("sandbox") ?? "";
    expect(sandbox).toContain("allow-scripts");
    expect(sandbox).toContain("allow-forms");
    expect(sandbox).toContain("allow-popups");
    expect(sandbox).not.toContain("allow-same-origin");
    expect(document.querySelector('a[target="_blank"]')).toBeNull();
    expect(screen.queryByRole("link")).toBeNull();
    expect(screen.queryByText("plugins.schema_qr_retry")).toBeNull();
    expect(
      (screen.getByText("plugins.schema_qr_verify_continue") as HTMLButtonElement).disabled,
    ).toBe(false);

    // 验证期间不继续轮询旧二维码
    await advancePoll();
    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(1);
  });

  it("验证通过 postMessage（只认自己 iframe 且 token 匹配）后自动续扫新二维码并重启轮询", async () => {
    mocks.invokePluginAction.mockResolvedValue({
      payload: {
        status: "risk_control",
        verify: {
          actionId: "login.verify",
          resumeActionId: "login.resume",
          params: { qrcodeKey: "key-1" },
          origin: "https://www.zhihu.com",
        },
      },
    });
    mocks.resumePluginLoginVerify.mockResolvedValue({
      kind: "qr",
      payload: {
        image: "data:image/png;base64,BBBB",
        poll: { actionId: "login.poll", params: { qrcodeKey: "key-2" }, intervalMs: 1000 },
      },
    });
    renderModal();
    await advancePoll();
    await drain();

    const frame = document.querySelector("iframe") as HTMLIFrameElement;
    // 伪造的 source / 错误 token 一律忽略
    window.dispatchEvent(
      new MessageEvent("message", {
        data: { type: "krss-login-verified", token: "tok-1" },
        source: window,
      }),
    );
    window.dispatchEvent(
      new MessageEvent("message", {
        data: { type: "krss-login-verified", token: "wrong-token" },
        source: frame.contentWindow,
      }),
    );
    await drain();
    expect(mocks.resumePluginLoginVerify).not.toHaveBeenCalled();

    window.dispatchEvent(
      new MessageEvent("message", {
        data: { type: "krss-login-verified", token: "tok-1" },
        source: frame.contentWindow,
      }),
    );
    await drain();

    expect(mocks.resumePluginLoginVerify).toHaveBeenCalledWith("bilicomments", "tok-1");
    expect(document.querySelector("iframe")).toBeNull();
    const qrImg = document.querySelector("img");
    expect(qrImg?.getAttribute("src")).toBe("data:image/png;base64,BBBB");

    // 续扫拿到新二维码后按新 poll.params 继续轮询
    mocks.invokePluginAction.mockClear();
    mocks.invokePluginAction.mockResolvedValue({ payload: { status: "success" } });
    await advancePoll();
    expect(mocks.invokePluginAction).toHaveBeenCalledWith("bilicomments", "login.poll", {
      surface: "settings.section",
      selection: {},
      params: { qrcodeKey: "key-2" },
    });
  });

  it("手动点「我已完成验证，继续扫码」也能续扫；续扫失败给出错误且可再试", async () => {
    mocks.invokePluginAction.mockResolvedValue({
      payload: {
        status: "risk_control",
        verify: {
          actionId: "login.verify",
          resumeActionId: "login.resume",
          params: { qrcodeKey: "key-1" },
          origin: "https://www.zhihu.com",
        },
      },
    });
    mocks.resumePluginLoginVerify.mockRejectedValueOnce(new Error("upstream timeout"));
    renderModal();
    await advancePoll();
    await drain();

    fireEvent.click(screen.getByText("plugins.schema_qr_verify_continue"));
    await drain();
    expect(mocks.resumePluginLoginVerify).toHaveBeenCalledTimes(1);
    expect(screen.getByText("upstream timeout")).toBeTruthy();
    // 失败后按钮仍可用，继续可重试并成功
    mocks.resumePluginLoginVerify.mockResolvedValueOnce({
      kind: "qr",
      payload: {
        image: "data:image/png;base64,CCCC",
        poll: { actionId: "login.poll", params: { qrcodeKey: "key-3" } },
      },
    });
    fireEvent.click(screen.getByText("plugins.schema_qr_verify_continue"));
    await drain();
    expect(mocks.resumePluginLoginVerify).toHaveBeenCalledTimes(2);
    expect(document.querySelector("iframe")).toBeNull();
    expect(document.querySelector("img")?.getAttribute("src")).toBe(
      "data:image/png;base64,CCCC",
    );
  });

  it("风控不带 verify（旧插件）：不渲染外链、停止轮询并给重试", async () => {
    mocks.invokePluginAction.mockResolvedValue({
      payload: { status: "risk_control", redirect: "javascript:alert(1)" },
    });
    renderModal();

    await advancePoll();
    await drain();

    expect(screen.getByText("plugins.schema_qr_verify_unsupported")).toBeTruthy();
    expect(screen.queryByRole("link")).toBeNull();
    expect(document.querySelector('a[target="_blank"]')).toBeNull();
    expect(screen.getByText("plugins.schema_qr_retry")).toBeTruthy();
    await advancePoll();
    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(1);
    expect(mocks.createPluginLoginVerifySession).not.toHaveBeenCalled();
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
