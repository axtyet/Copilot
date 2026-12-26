import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook } from "@testing-library/react";
import { useReadDecisionSetting } from "./useReadDecisionSetting";
import {
  isValidReadDecision,
  READ_DECISION_OPTIONS,
  resolveEntryViewType,
} from "@/lib/read-decision";

/**
 * 2026-12-24：按视图「已读判定」口径测试：
 * - 滚动类默认「点开才标已读」，视频 / 播客默认「播完自动标已读」；
 * - 显式 readDecisionByView 优先；旧键（scrollReadByView / timing / 播完布尔）按迁移规则解析；
 * - 不再读取已移除的通用 markReadOnScroll。
 */
const state = vi.hoisted(() => ({
  ui: {} as Record<string, unknown>,
  setUISetting: vi.fn(),
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) => state.ui[key],
  setUISetting: state.setUISetting,
  getUISettings: () => state.ui,
}));

const TIMING = {
  article: "scrollPast",
  picture: "scrollPast",
  notification: "scrollPast",
  social: "scrollPast",
  video: "scrollPast",
  podcast: "scrollPast",
};

describe("useReadDecisionSetting（按视图已读判定）", () => {
  beforeEach(() => {
    state.ui = {
      readDecisionByView: {},
      scrollReadTimingByView: { ...TIMING },
    };
    state.setUISetting.mockClear();
  });

  it("默认档：滚动类（含推荐）点开才标已读，视频 / 播客播完自动标已读", () => {
    const { result } = renderHook(() => useReadDecisionSetting());

    expect(result.current.getDecision("recommended")).toBe("clickOnly");
    expect(result.current.getDecision("article")).toBe("clickOnly");
    expect(result.current.getDecision("picture")).toBe("clickOnly");
    expect(result.current.getDecision("notification")).toBe("clickOnly");
    expect(result.current.getDecision("social")).toBe("clickOnly");
    expect(result.current.getDecision("video")).toBe("onFinish");
    expect(result.current.getDecision("podcast")).toBe("onFinish");

    for (const view of ["recommended", "article", "picture", "notification", "social", "video", "podcast"] as const) {
      expect(result.current.resolveFor(view)).toBe(false);
    }
    expect(result.current.marksReadOnOpenFor("recommended")).toBe(true);
    expect(result.current.marksReadOnOpenFor("article")).toBe(true);
    expect(result.current.marksReadOnOpenFor("video")).toBe(false);
    expect(result.current.marksReadOnOpenFor("podcast")).toBe(false);
  });

  it("旧键迁移：按视图 on/off 与判定时机继续生效，inherit 回落新默认 clickOnly", () => {
    state.ui = {
      ...state.ui,
      scrollReadByView: {
        article: "off",
        picture: "on",
        notification: "on",
        social: "inherit",
      },
      scrollReadTimingByView: { ...TIMING, notification: "onVisible" },
    };
    const { result } = renderHook(() => useReadDecisionSetting());

    expect(result.current.getDecision("article")).toBe("clickOnly");
    expect(result.current.getDecision("picture")).toBe("scrollPast");
    expect(result.current.getDecision("notification")).toBe("onVisible");
    expect(result.current.getDecision("social")).toBe("clickOnly");
    expect(result.current.resolveFor("article")).toBe(false);
    expect(result.current.resolveFor("picture")).toBe(true);
    expect(result.current.resolveFor("notification")).toBe(true);
    expect(result.current.timingFor("picture")).toBe("scrollPast");
    expect(result.current.timingFor("notification")).toBe("onVisible");
  });

  it("旧键迁移：视频 / 播客旧的播完开关关闭 → clickOnly；未设 → onFinish", () => {
    state.ui = {
      ...state.ui,
      videoMarkReadOnFinish: false,
      podcastMarkReadOnFinish: true,
    };
    const { result } = renderHook(() => useReadDecisionSetting());
    expect(result.current.getDecision("video")).toBe("clickOnly");
    expect(result.current.getDecision("podcast")).toBe("onFinish");
    expect(result.current.marksReadOnOpenFor("video")).toBe(true);
    expect(result.current.marksReadOnOpenFor("podcast")).toBe(false);
  });

  it("新键显式设置优先于旧键（含手动标记已读与视频播完）", () => {
    state.ui = {
      readDecisionByView: {
        article: "manual",
        picture: "onVisible",
        video: "manual",
        podcast: "clickOnly",
      },
      scrollReadByView: { article: "on", picture: "on" },
      scrollReadTimingByView: { ...TIMING },
      videoMarkReadOnFinish: true,
      podcastMarkReadOnFinish: true,
    };
    const { result } = renderHook(() => useReadDecisionSetting());

    expect(result.current.getDecision("article")).toBe("manual");
    expect(result.current.getDecision("picture")).toBe("onVisible");
    expect(result.current.getDecision("video")).toBe("manual");
    expect(result.current.getDecision("podcast")).toBe("clickOnly");
    expect(result.current.marksReadOnOpenFor("article")).toBe(false);
    expect(result.current.marksReadOnOpenFor("picture")).toBe(true);
    expect(result.current.marksReadOnOpenFor("video")).toBe(false);
    expect(result.current.marksReadOnOpenFor("podcast")).toBe(true);
    expect(result.current.resolveFor("picture")).toBe(true);
    expect(result.current.resolveFor("article")).toBe(false);
  });

  it("视频 / 播客同样可选滚出顶部 / 看到即已读，并启用对应滚动判定", () => {
    state.ui = {
      ...state.ui,
      readDecisionByView: {
        video: "scrollPast",
        podcast: "onVisible",
      },
    };
    const { result } = renderHook(() => useReadDecisionSetting());

    expect(result.current.getDecision("video")).toBe("scrollPast");
    expect(result.current.resolveFor("video")).toBe(true);
    expect(result.current.timingFor("video")).toBe("scrollPast");
    expect(result.current.marksReadOnOpenFor("video")).toBe(true);
    expect(result.current.getDecision("podcast")).toBe("onVisible");
    expect(result.current.resolveFor("podcast")).toBe(true);
    expect(result.current.timingFor("podcast")).toBe("onVisible");
    expect(result.current.marksReadOnOpenFor("podcast")).toBe(true);
  });

  it("setDecision 只写显式改动的视图（合并既有映射）", () => {
    state.ui = { ...state.ui, readDecisionByView: { article: "manual" } };
    const { result } = renderHook(() => useReadDecisionSetting());

    result.current.setDecision("video", "clickOnly");
    expect(state.setUISetting).toHaveBeenCalledWith("readDecisionByView", {
      article: "manual",
      video: "clickOnly",
    });

    result.current.setDecision("article", "scrollPast");
    expect(state.setUISetting).toHaveBeenLastCalledWith("readDecisionByView", {
      article: "scrollPast",
    });
  });

  it("推荐视图独立解析：显式可设滚动 / 手动，不跟随文章档；未知 contentType 按默认点开才标已读", () => {
    state.ui = {
      ...state.ui,
      readDecisionByView: { recommended: "scrollPast", article: "manual" },
    };
    const view = renderHook(() => useReadDecisionSetting());
    expect(view.result.current.getDecision("recommended")).toBe("scrollPast");
    expect(view.result.current.resolveFor("recommended")).toBe(true);
    expect(view.result.current.timingFor("recommended")).toBe("scrollPast");
    expect(view.result.current.marksReadOnOpenFor("recommended")).toBe(true);
    // 文章档显式 manual 不影响推荐视图
    expect(view.result.current.marksReadOnOpenFor("article")).toBe(false);

    state.ui = {
      ...state.ui,
      readDecisionByView: { recommended: "manual" },
    };
    const manualView = renderHook(() => useReadDecisionSetting());
    expect(manualView.result.current.marksReadOnOpenFor("recommended")).toBe(false);
    expect(manualView.result.current.resolveFor("recommended")).toBe(false);

    const { result } = renderHook(() => useReadDecisionSetting());
    result.current.setDecision("recommended", "onVisible");
    expect(state.setUISetting).toHaveBeenCalledWith("readDecisionByView", {
      recommended: "onVisible",
    });
    expect(result.current.marksReadOnOpenFor(undefined)).toBe(true);
  });

  it("推荐视图独有「跟随所属视图」档：其他视图选项不含它", () => {
    expect(READ_DECISION_OPTIONS.recommended).toContain("followEntryView");
    for (const view of [
      "article",
      "picture",
      "notification",
      "social",
      "video",
      "podcast",
    ] as const) {
      expect(READ_DECISION_OPTIONS[view]).not.toContain("followEntryView");
      expect(isValidReadDecision(view, "followEntryView")).toBe(false);
    }
    expect(isValidReadDecision("recommended", "followEntryView")).toBe(true);
    expect(resolveEntryViewType("video")).toBe("video");
    expect(resolveEntryViewType(undefined)).toBe("article");
    expect(resolveEntryViewType("unknown")).toBe("article");
  });

  it("推荐视图「跟随所属视图」：按条目所属内容类型视图自己的已读判定解析", () => {
    state.ui = {
      readDecisionByView: {
        recommended: "followEntryView",
        article: "manual",
        picture: "onVisible",
        social: "scrollPast",
        video: "onFinish",
        podcast: "clickOnly",
        notification: "manual",
      },
    };
    const { result } = renderHook(() => useReadDecisionSetting());

    expect(result.current.getDecision("recommended")).toBe("followEntryView");
    expect(result.current.getDecisionForEntry("recommended", "article")).toBe(
      "manual",
    );
    expect(result.current.getDecisionForEntry("recommended", "picture")).toBe(
      "onVisible",
    );
    expect(result.current.getDecisionForEntry("recommended", "social")).toBe(
      "scrollPast",
    );
    expect(result.current.getDecisionForEntry("recommended", "video")).toBe(
      "onFinish",
    );
    expect(result.current.getDecisionForEntry("recommended", "podcast")).toBe(
      "clickOnly",
    );
    expect(
      result.current.getDecisionForEntry("recommended", "notification"),
    ).toBe("manual");

    expect(result.current.marksReadOnOpenForEntry("recommended", "article")).toBe(
      false,
    );
    expect(result.current.marksReadOnOpenForEntry("recommended", "picture")).toBe(
      true,
    );
    expect(result.current.marksReadOnOpenForEntry("recommended", "video")).toBe(
      false,
    );
    expect(result.current.marksReadOnOpenForEntry("recommended", "podcast")).toBe(
      true,
    );
    expect(
      result.current.scrollTimingForEntry("recommended", "article"),
    ).toBeNull();
    expect(
      result.current.scrollTimingForEntry("recommended", "picture"),
    ).toBe("onVisible");
    expect(result.current.scrollTimingForEntry("recommended", "social")).toBe(
      "scrollPast",
    );
    expect(result.current.scrollTimingForEntry("recommended", "video")).toBeNull();
    expect(result.current.resolveForEntry("recommended", "social")).toBe(true);
    expect(result.current.resolveForEntry("recommended", "article")).toBe(false);
    // 非推荐视图仍按当前视图自身解析，不受推荐档位影响
    expect(result.current.getDecisionForEntry("article", "video")).toBe("manual");
    expect(result.current.resolveForEntry("article", "video")).toBe(false);
  });

  it("推荐视图未选「跟随所属视图」时，条目统一按推荐视图自己的已读判定解析", () => {
    state.ui = {
      readDecisionByView: { recommended: "manual", article: "onVisible" },
    };
    const { result } = renderHook(() => useReadDecisionSetting());

    expect(result.current.getDecisionForEntry("recommended", "article")).toBe(
      "manual",
    );
    expect(result.current.marksReadOnOpenForEntry("recommended", "article")).toBe(
      false,
    );
    expect(
      result.current.scrollTimingForEntry("recommended", "article"),
    ).toBeNull();
  });
});