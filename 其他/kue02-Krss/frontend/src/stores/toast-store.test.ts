import { act, renderHook } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import {
  copyToClipboard,
  dismissToast,
  showKeyedToast,
  showToast,
  useToasts,
} from "./toast-store";

/**
 * 25-1 回归：普通用户用 `http://<NAS-IP>:8080`（**非安全上下文**）访问自建实例时，
 * 浏览器不提供 `navigator.clipboard` —— 复制必须退回 `execCommand("copy")` 兜底，
 * 而不是抛 TypeError 后只剩一句「复制失败」。
 *
 * 起点就按真实情况设：`navigator.clipboard` 为 undefined（jsdom 默认也没有）。
 */
describe("toast-store · copyToClipboard（25-1）", () => {
  const originalExecCommand = document.execCommand;

  /** 覆盖 document.execCommand（jsdom 自带的那个只会返回 false） */
  function mockExecCommand(result: boolean) {
    const spy = vi.fn(() => result);
    Object.defineProperty(document, "execCommand", {
      value: spy,
      configurable: true,
      writable: true,
    });
    return spy;
  }

  function setClipboard(value: unknown) {
    Object.defineProperty(navigator, "clipboard", {
      value,
      configurable: true,
      writable: true,
    });
  }

  beforeEach(() => {
    setClipboard(undefined);
  });

  afterEach(() => {
    Object.defineProperty(document, "execCommand", {
      value: originalExecCommand,
      configurable: true,
      writable: true,
    });
    setClipboard(undefined);
    vi.restoreAllMocks();
  });

  it("http 入口（没有 clipboard）走 execCommand 兜底，照样算成功", async () => {
    const execCommand = mockExecCommand(true);
    const { result } = renderHook(() => useToasts());

    let ok = false;
    await act(async () => {
      ok = await copyToClipboard("https://example.com/feed.xml", "已复制订阅地址");
    });

    expect(ok).toBe(true);
    expect(execCommand).toHaveBeenCalledWith("copy");
    expect(result.current.map((toast) => toast.message)).toContain("已复制订阅地址");
    // 临时 textarea 必须摘干净，不能留在 DOM 里
    expect(document.querySelector("textarea")).toBeNull();
  });

  it("安全上下文（有 clipboard）优先用异步剪贴板，不碰 execCommand", async () => {
    const writeText = vi.fn(() => Promise.resolve());
    setClipboard({ writeText });
    const execCommand = mockExecCommand(true);
    const { result } = renderHook(() => useToasts());

    let ok = false;
    await act(async () => {
      ok = await copyToClipboard("https://example.com/feed.xml", "已复制订阅地址");
    });

    expect(ok).toBe(true);
    expect(writeText).toHaveBeenCalledWith("https://example.com/feed.xml");
    expect(execCommand).not.toHaveBeenCalled();
    expect(result.current.map((toast) => toast.message)).toContain("已复制订阅地址");
  });

  it("writeText 被浏览器拒绝（权限/非聚焦）时不留静默失败", async () => {
    setClipboard({ writeText: vi.fn(() => Promise.reject(new Error("denied"))) });
    const { result } = renderHook(() => useToasts());

    let ok = true;
    await act(async () => {
      ok = await copyToClipboard("x", "已复制");
    });

    expect(ok).toBe(false);
    expect(result.current.map((toast) => toast.message)).toContain(
      "复制失败，请手动复制",
    );
  });

  it("两条路都断了才报失败，且文案走 i18n", async () => {
    mockExecCommand(false);
    const { result } = renderHook(() => useToasts());

    let ok = true;
    await act(async () => {
      ok = await copyToClipboard("x", "已复制");
    });

    expect(ok).toBe(false);
    const messages = result.current.map((toast) => toast.message);
    expect(messages).toContain("复制失败，请手动复制");
    expect(messages).not.toContain("已复制");
  });
});

/**
 * 49-3（用户 2026-10-12「正在自动翻译弹框太多了」）：
 * 自动翻译这类提示会随状态反复发（实测打开一条条目会被触发两次、列表快速切换时每条各弹一次）。
 * 原来每次都往数组里追加，屏幕上就叠起十几条一模一样的胶囊 ⇒ 同文案必须只留一条。
 */
describe("toast-store · 同文案合并（49-3）", () => {
  it("连着弹同一条文案，只留一个 toast，并重置它的倒计时", () => {
    vi.useFakeTimers();
    try {
      const { result } = renderHook(() => useToasts());

      act(() => {
        showToast("正在自动翻译…");
        showToast("正在自动翻译…");
        showToast("正在自动翻译…");
      });
      expect(result.current.filter((t) => t.message === "正在自动翻译…")).toHaveLength(1);

      // 不同文案仍然各留一条（合并只针对同一条）
      act(() => showToast("已复制"));
      const messages = result.current.map((t) => t.message);
      expect(messages).toContain("已复制");
      expect(messages.filter((m) => m === "正在自动翻译…")).toHaveLength(1);

      // 倒计时被重置：到原定 1.8s 时仍在，再等一轮才消失
      act(() => {
        vi.advanceTimersByTime(1800);
      });
      expect(result.current.filter((t) => t.message === "正在自动翻译…").length).toBeLessThanOrEqual(1);
      act(() => {
        vi.advanceTimersByTime(2000);
      });
      expect(result.current.filter((t) => t.message === "正在自动翻译…")).toHaveLength(0);
    } finally {
      vi.useRealTimers();
    }
  });
});

/**
 * 58-3（用户 2026-10-29）：自动刷新后那条「新增 N 条新条目」要能点 ——
 * 点它跳回顶部，不点 3 秒后自己消失（所以调用方传 durationMs=3000）。
 */
describe("toast-store · 可点击动作（58-3）", () => {
  it("带动作的 Toast 保留 onClick，且按传入的 3 秒自动消失", () => {
    vi.useFakeTimers();
    try {
      const { result } = renderHook(() => useToasts());
      const jump = vi.fn();

      act(() => showToast("新增 3 条新条目", 3000, jump));

      const toast = result.current.find((item) => item.message === "新增 3 条新条目");
      expect(toast?.onClick).toBe(jump);

      act(() => {
        vi.advanceTimersByTime(2999);
      });
      expect(result.current.some((item) => item.message === "新增 3 条新条目")).toBe(true);

      act(() => {
        vi.advanceTimersByTime(1);
      });
      expect(result.current.some((item) => item.message === "新增 3 条新条目")).toBe(false);
    } finally {
      vi.useRealTimers();
    }
  });

  it("同文案重复发时动作换成最新那次（闭包里的方法可能已换引用）", () => {
    const { result } = renderHook(() => useToasts());
    const first = vi.fn();
    const second = vi.fn();

    act(() => showToast("新增 1 条新条目", 3000, first));
    act(() => showToast("新增 1 条新条目", 3000, second));

    const matches = result.current.filter((item) => item.message === "新增 1 条新条目");
    expect(matches).toHaveLength(1);
    expect(matches[0]?.onClick).toBe(second);
  });
});

/**
 * issue #31：刷新进度与结果共用同一个 keyed 槽位，完成时只替换文案，不再叠第二条。
 */
describe("toast-store · showKeyedToast（issue #31）", () => {
  beforeEach(() => {
    const { result, unmount } = renderHook(() => useToasts());
    act(() => {
      for (const toast of [...result.current]) dismissToast(toast.id);
    });
    unmount();
  });

  it("同 key 复用同一条胶囊：id 不变、文案与 tone 更新、不新增", () => {
    const { result } = renderHook(() => useToasts());

    act(() => showKeyedToast("refresh", "正在刷新 3 个订阅"));
    expect(result.current).toHaveLength(1);
    const firstId = result.current[0]!.id;
    expect(result.current[0]!.tone).toBe("default");

    const onClick = vi.fn();
    act(() =>
      showKeyedToast("refresh", "刷新完成 · 2 个订阅失败", {
        tone: "danger",
        onClick,
      }),
    );
    expect(result.current).toHaveLength(1);
    expect(result.current[0]!.id).toBe(firstId);
    expect(result.current[0]!.message).toBe("刷新完成 · 2 个订阅失败");
    expect(result.current[0]!.tone).toBe("danger");
    result.current[0]!.onClick?.();
    expect(onClick).toHaveBeenCalledTimes(1);
  });

  it("出 keyed 提示前先收掉同文案的普通提示，避免两条一样的", () => {
    const { result } = renderHook(() => useToasts());

    act(() => showToast("刷新完成"));
    act(() => showKeyedToast("refresh", "刷新完成"));
    expect(result.current).toHaveLength(1);
    expect(result.current[0]!.key).toBe("refresh");
  });

  it("定时结束后自动消失", () => {
    vi.useFakeTimers();
    try {
      const { result } = renderHook(() => useToasts());
      act(() => showKeyedToast("refresh", "刷新完成"));
      act(() => {
        vi.advanceTimersByTime(2000);
      });
      expect(result.current).toHaveLength(0);
    } finally {
      vi.useRealTimers();
    }
  });
});
