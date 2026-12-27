import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act } from "@testing-library/react";
import { updateEntryReadStatus } from "@/api";
import { queryClient } from "@/lib/queryClient";
import {
  buildVideoSession,
  isMiniSupportedKind,
  registerLivePlayerHooks,
  shouldFloatOnDetach,
  useVideoPlayerStore,
  type VideoSession,
} from "./video-player-store";
import { markReadCompleteOnce } from "@/hooks/useEntryFeedback";
import type { Entry, Feed } from "@/types/api";

vi.mock("@/api", () => ({
  updateEntryReadStatus: vi.fn().mockResolvedValue(undefined),
}));

vi.mock("@/hooks/useEntries", () => ({
  patchEntriesReadStatus: vi.fn(),
}));

vi.mock("@/components/entry-list/deferred-removal", () => ({
  deferUnreadRemovals: vi.fn(),
  patchDeferredEntry: vi.fn(),
}));

vi.mock("@/hooks/useEntryFeedback", () => ({
  markReadCompleteOnce: vi.fn(),
}));

vi.mock("@/hooks/useUISettings", () => ({
  getUISettings: vi.fn(() => ({})),
}));

import { getUISettings } from "@/hooks/useUISettings";

/** resolveDetach 的非浮起回收走 0ms 定时器（StrictMode 瞬态 detach 不立即清），断言清空前先 flush。 */
async function flushPendingVideoClear(): Promise<void> {
  await act(async () => {
    await new Promise((resolve) => setTimeout(resolve, 0));
  });
}

function makeSession(overrides: Partial<VideoSession> = {}): VideoSession {
  return {
    entryId: "e1",
    feedId: "f1",
    title: "一个视频",
    feedTitle: "频道",
    kind: "direct",
    src: "/api/video/e1",
    resumeAt: 0,
    ...overrides,
  };
}

describe("纯函数：源类型判定", () => {
  it("直链、B 站渐进式与 DASH 支持小窗；iframe 不支持", () => {
    expect(isMiniSupportedKind("direct")).toBe(true);
    expect(isMiniSupportedKind("bili-progressive")).toBe(true);
    expect(isMiniSupportedKind("bili-dash")).toBe(true);
    expect(isMiniSupportedKind("iframe")).toBe(false);
  });

  it("只有手动点播 + 正在播放 + 源类型支持才在离开时升起小窗", () => {
    expect(
      shouldFloatOnDetach({ manual: true, playing: true, kind: "direct" }),
    ).toBe(true);
    // 未经手动点播（如自动续播）：不升起
    expect(
      shouldFloatOnDetach({ manual: false, playing: true, kind: "direct" }),
    ).toBe(false);
    // 手动暂停后离开 → 不升起
    expect(
      shouldFloatOnDetach({ manual: true, playing: false, kind: "direct" }),
    ).toBe(false);
    // DASH 现在也支持跟随；iframe 即使手动在播也不接管
    expect(
      shouldFloatOnDetach({ manual: true, playing: true, kind: "bili-dash" }),
    ).toBe(true);
    expect(
      shouldFloatOnDetach({ manual: true, playing: true, kind: "iframe" }),
    ).toBe(false);
  });
});

describe("视频小窗 store 状态机", () => {
  beforeEach(() => {
    useVideoPlayerStore.getState().close();
  });

  it("挂载新会话：详情打开、未升起小窗，返回续播位置 0", () => {
    const resumeAt = useVideoPlayerStore
      .getState()
      .attachDetail(makeSession(), "video");
    expect(resumeAt).toBe(0);
    const state = useVideoPlayerStore.getState();
    expect(state.detailOpen).toBe(true);
    expect(state.floating).toBe(false);
    expect(state.session?.entryId).toBe("e1");
  });

  it("手动点播后正在播放再离开：升起小窗并保留当前进度", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(12.5, 120);

    useVideoPlayerStore.getState().detachDetail();

    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(true);
    expect(state.detailOpen).toBe(false);
    expect(state.session?.entryId).toBe("e1");
    expect(state.session?.resumeAt).toBeCloseTo(12.5);
    expect(state.currentTime).toBeCloseTo(12.5);
  });

  it("未经手动点播（自动续播）离开：不升起小窗并清空会话", async () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    // 自动续播上报在播，但没有 markManual
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(3, 120);

    useVideoPlayerStore.getState().detachDetail();
    await flushPendingVideoClear();

    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(false);
    expect(state.session).toBeNull();
  });

  it("手动点播但已暂停再离开：不升起无播放的小窗", async () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportPause();

    useVideoPlayerStore.getState().detachDetail();
    await flushPendingVideoClear();

    expect(useVideoPlayerStore.getState().floating).toBe(false);
    expect(useVideoPlayerStore.getState().session).toBeNull();
  });

  it("iframe 源即使手动在播也不升起小窗；DASH 可以跟随", async () => {
    // iframe：不升起
    useVideoPlayerStore.getState().close();
    useVideoPlayerStore
      .getState()
      .attachDetail(makeSession({ kind: "iframe" }), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().detachDetail();
    await flushPendingVideoClear();
    expect(useVideoPlayerStore.getState().floating).toBe(false);
    expect(useVideoPlayerStore.getState().session).toBeNull();

    // DASH：手动在播可以升起，并把 MPD 带到小窗会话
    useVideoPlayerStore.getState().close();
    useVideoPlayerStore
      .getState()
      .attachDetail(makeSession({ kind: "bili-dash", mpd: '<MPD/>' }), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().detachDetail();
    const dashState = useVideoPlayerStore.getState();
    expect(dashState.floating).toBe(true);
    expect(dashState.session?.mpd).toBe('<MPD/>');
  });

  it("手动点播后暂停、再手动播放：再次切走仍能升起小窗（手动标记不被暂停清掉）", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(4, 120);
    // 手动暂停
    useVideoPlayerStore.getState().reportPause();
    // 再点播放键恢复（无需重复 markManual，或用 pointerdown 再标一次也幂等）
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();

    useVideoPlayerStore.getState().detachDetail();

    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(true);
    expect(state.session?.resumeAt).toBeCloseTo(4);
  });

  it("切清晰度自动续播不清手动标记：再次切走仍能升起小窗", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    // 切清晰度 reload：播放状态上报保持，manual 不被清
    useVideoPlayerStore.getState().reportPause();
    useVideoPlayerStore.getState().reportPlay();

    useVideoPlayerStore.getState().detachDetail();
    expect(useVideoPlayerStore.getState().floating).toBe(true);
  });

  it("小窗接管时打开另一条视频：旧会话被替换", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession({ entryId: "e1" }), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().detachDetail();
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    const resumeAt = useVideoPlayerStore
      .getState()
      .attachDetail(makeSession({ entryId: "e2" }), "video");
    expect(resumeAt).toBe(0);
    const state = useVideoPlayerStore.getState();
    expect(state.session?.entryId).toBe("e2");
    expect(state.floating).toBe(false);
    expect(state.detailOpen).toBe(true);
  });

  it("回到同一视频详情：小窗让位合并，返回记录的续播位置", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(20, 120);
    useVideoPlayerStore.getState().detachDetail();

    expect(useVideoPlayerStore.getState().floating).toBe(true);

    const resumeAt = useVideoPlayerStore
      .getState()
      .attachDetail(makeSession(), "video");
    expect(resumeAt).toBeCloseTo(20);
    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(false);
    expect(state.detailOpen).toBe(true);
    // 合并瞬间不沿用旧 playing：自动续播被拦截也不误报在播
    expect(state.playing).toBe(false);
  });

  it("合并回详情后真实 onPlay 上报在播，再次切走仍能升起小窗", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(20, 120);
    useVideoPlayerStore.getState().detachDetail();
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    // 详情播放器真实起播后才上报在播
    useVideoPlayerStore.getState().reportPlay();
    expect(useVideoPlayerStore.getState().playing).toBe(true);

    useVideoPlayerStore.getState().detachDetail();
    expect(useVideoPlayerStore.getState().floating).toBe(true);
  });

  it("reportVolume 记录静音态与音量；清空会话时复位为有声、满音量", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().reportVolume(true, 0.4);
    let state = useVideoPlayerStore.getState();
    expect(state.muted).toBe(true);
    expect(state.volume).toBeCloseTo(0.4);

    // 音量拖到 0（未静音）也如实保留，不能被归一成满音量。
    useVideoPlayerStore.getState().reportVolume(false, 0);
    state = useVideoPlayerStore.getState();
    expect(state.muted).toBe(false);
    expect(state.volume).toBe(0);

    useVideoPlayerStore.getState().close();
    state = useVideoPlayerStore.getState();
    expect(state.muted).toBe(false);
    expect(state.volume).toBe(1);
  });

  it("resumeFor 仅对同一正在接管的条目返回续播位置", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(15, 120);
    useVideoPlayerStore.getState().detachDetail();

    expect(useVideoPlayerStore.getState().resumeFor("e1")).toBeCloseTo(15);
    expect(useVideoPlayerStore.getState().resumeFor("e2")).toBeNull();

    // 合并回详情后不再提供续播位置
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    expect(useVideoPlayerStore.getState().resumeFor("e1")).toBeNull();
  });

  it("reportPlay / markManual 命中归属时取消挂起的会话回收定时器", async () => {
    useVideoPlayerStore.getState().close();
    useVideoPlayerStore.getState().attachEmbed(makeSession(), "social");
    // 未手动点播：卸载进入 0ms 瞬态回收窗口（pendingClearTimer 已挂起）
    useVideoPlayerStore.getState().detachEmbed("e1");

    // 回收前本条目再次起播 / 点播：命中归属，取消 pending clear，会话不得被定时器清掉
    useVideoPlayerStore.getState().reportPlay("e1");
    useVideoPlayerStore.getState().markManual("e1");
    await flushPendingVideoClear();

    const state = useVideoPlayerStore.getState();
    expect(state.session?.entryId).toBe("e1");
    expect(state.playing).toBe(true);
    expect(state.manual).toBe(true);
  });

  it("reportPlay / markManual 非归属不取消挂起回收（门控仍生效）", async () => {
    useVideoPlayerStore.getState().close();
    useVideoPlayerStore.getState().attachEmbed(makeSession({ entryId: "owner-a" }), "social");
    useVideoPlayerStore.getState().detachEmbed("owner-a");

    // 异条目上报：归属不匹配，不取消定时器，到点照常回收
    useVideoPlayerStore.getState().reportPlay("other");
    useVideoPlayerStore.getState().markManual("other");
    await flushPendingVideoClear();

    expect(useVideoPlayerStore.getState().session).toBeNull();
  });

  it("setSource / setDash / reportKind 回填媒体地址、MPD 与源类型", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().setSource("/api/video/e1?token=abc");
    expect(useVideoPlayerStore.getState().session?.src).toBe(
      "/api/video/e1?token=abc",
    );
    useVideoPlayerStore.getState().setDash("<MPD/>");
    expect(useVideoPlayerStore.getState().session?.mpd).toBe("<MPD/>");
    useVideoPlayerStore.getState().reportKind("bili-dash");
    expect(useVideoPlayerStore.getState().session?.kind).toBe("bili-dash");
  });

  it("详情内播完：保留会话、标记不在播；不重播直接离开则清空会话", async () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(20, 120);
    useVideoPlayerStore.getState().reportEnded();

    let state = useVideoPlayerStore.getState();
    // 会话保留（供重播后再次跟随），仅不在播
    expect(state.session?.entryId).toBe("e1");
    expect(state.floating).toBe(false);
    expect(state.playing).toBe(false);
    expect(state.duration).toBeCloseTo(120);

    // 不重播直接离开：playing=false → 不升起，清空会话
    useVideoPlayerStore.getState().detachDetail();
    await flushPendingVideoClear();
    state = useVideoPlayerStore.getState();
    expect(state.session).toBeNull();
    expect(state.floating).toBe(false);
  });

  it("详情内播完后重播并播放中，切走照常升起小窗，续播位置为重播位置", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(20, 120);
    useVideoPlayerStore.getState().reportEnded();

    // 重播：接管 + 起播，进度回到接近 0（不是停在 20s）
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(0.9, 120);

    useVideoPlayerStore.getState().detachDetail();

    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(true);
    expect(state.session?.entryId).toBe("e1");
    expect(state.session?.resumeAt).toBeCloseTo(0.9, 1);
  });

  it("小窗内播完：关闭小窗并清理会话", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().detachDetail();
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    useVideoPlayerStore.getState().reportEnded();

    const state = useVideoPlayerStore.getState();
    expect(state.session).toBeNull();
    expect(state.floating).toBe(false);
    expect(state.manual).toBe(false);
  });

  it("播完自动标已读后失效未读数与推荐计数缓存（issue #19）", () => {
    const invalidateSpy = vi.spyOn(queryClient, "invalidateQueries");
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().reportEnded();
    expect(invalidateSpy).toHaveBeenCalledWith({ queryKey: ["unreadCounts"] });
    expect(invalidateSpy).toHaveBeenCalledWith({
      queryKey: ["entries", "count"],
    });
    invalidateSpy.mockRestore();
    useVideoPlayerStore.getState().close();
  });

  it("close 清空会话并停止接管", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().detachDetail();
    useVideoPlayerStore.getState().close();

    const state = useVideoPlayerStore.getState();
    expect(state.session).toBeNull();
    expect(state.floating).toBe(false);
    expect(state.manual).toBe(false);
  });
});

describe("非视频视图内嵌会话（attachEmbed / detachEmbed / floatEmbed）", () => {
  beforeEach(() => {
    useVideoPlayerStore.getState().close();
  });

  it("attachEmbed 登记内嵌会话并按当前路由补返回地址；attachDetail 不捕获返回地址", () => {
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "emb1" }), "social");
    let state = useVideoPlayerStore.getState();
    expect(state.session?.entryId).toBe("emb1");
    expect(state.detailOpen).toBe(false);
    expect(state.floating).toBe(false);
    expect(state.session?.returnHref).toContain("/all/emb1");

    // 详情路径不带返回地址：缺省兜底到视频视图
    useVideoPlayerStore.getState().close();
    useVideoPlayerStore
      .getState()
      .attachDetail(makeSession({ entryId: "det1" }), "video");
    state = useVideoPlayerStore.getState();
    expect(state.session?.returnHref).toBeUndefined();
  });

  it("显式传入的 returnHref 优先于当前路由兜底", () => {
    useVideoPlayerStore
      .getState()
      .attachEmbed(
        makeSession({ entryId: "fav1", returnHref: "/favorites/fav1" }),
        "social",
      );
    expect(useVideoPlayerStore.getState().session?.returnHref).toBe(
      "/favorites/fav1",
    );
  });

  it("detachEmbed：手动在播且源支持 → 升起小窗；否则清空会话", async () => {
    // 符合口径
    useVideoPlayerStore.getState().attachEmbed(makeSession(), "social");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(9, 120);
    useVideoPlayerStore.getState().detachEmbed("e1");
    let state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(true);
    expect(state.session?.resumeAt).toBeCloseTo(9);

    // 未手动点播：清空
    useVideoPlayerStore.getState().close();
    useVideoPlayerStore.getState().attachEmbed(makeSession(), "social");
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().detachEmbed("e1");
    await flushPendingVideoClear();
    state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(false);
    expect(state.session).toBeNull();

    // iframe 源：清空
    useVideoPlayerStore.getState().close();
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ kind: "iframe" }), "social");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().detachEmbed("e1");
    await flushPendingVideoClear();
    state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(false);
    expect(state.session).toBeNull();
  });

  it("floatEmbed：滚出视口且符合口径升起小窗；不满足口径保持会话不动", () => {
    useVideoPlayerStore.getState().attachEmbed(makeSession(), "article");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(14, 120);

    // 暂停态：不升起，会话保留；暂停同时清掉 stale manual（回到空闲会话）
    useVideoPlayerStore.getState().reportPause();
    useVideoPlayerStore.getState().floatEmbed("e1");
    let state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(false);
    expect(state.session?.entryId).toBe("e1");
    expect(state.manual).toBe(false);

    // 恢复在播：用户重新点播会再次走 takeover 标记 manual，随后滚出照常升起
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().floatEmbed("e1");
    state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(true);
    expect(state.session?.resumeAt).toBeCloseTo(14);
  });

  it("暂停 / 播完后 stale manual 不再把空闲会话判为活跃：另一条目挂载可替换", () => {
    // A 手动点播并在播，随后暂停 → manual 复位，会话回到空闲
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "paused-a" }), "social");
    useVideoPlayerStore.getState().markManual("paused-a");
    useVideoPlayerStore.getState().reportPlay("paused-a");
    useVideoPlayerStore.getState().reportPause("paused-a");
    expect(useVideoPlayerStore.getState().manual).toBe(false);

    // B 挂载：空闲 A 允许被替换
    const resume = useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "paused-b" }), "social");
    expect(resume).toBe(0);
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("paused-b");

    // 播完同样复位 manual（非详情态）
    useVideoPlayerStore.getState().close();
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "ended-a" }), "social");
    useVideoPlayerStore.getState().markManual("ended-a");
    useVideoPlayerStore.getState().reportPlay("ended-a");
    useVideoPlayerStore.getState().reportEnded("ended-a");
    expect(useVideoPlayerStore.getState().manual).toBe(false);

    const resume2 = useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "ended-b" }), "social");
    expect(resume2).toBe(0);
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("ended-b");
  });

  it("浮起 / 详情打开态暂停或播完保留 manual，不误清接管标记", () => {
    // 详情态：detailOpen=true，暂停不清 manual
    useVideoPlayerStore.getState().attachDetail(makeSession({ entryId: "d1" }), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportPause();
    expect(useVideoPlayerStore.getState().manual).toBe(true);

    // 浮起态：先在播状态浮起，小窗内暂停不清 manual
    useVideoPlayerStore.getState().close();
    useVideoPlayerStore.getState().attachDetail(makeSession({ entryId: "d2" }), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().detachDetail();
    expect(useVideoPlayerStore.getState().floating).toBe(true);
    useVideoPlayerStore.getState().reportPause();
    expect(useVideoPlayerStore.getState().manual).toBe(true);
  });

  it("同一条目重新挂载：小窗交回内嵌宿主并返回续播位置", () => {
    useVideoPlayerStore.getState().attachEmbed(makeSession(), "social");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(22, 120);
    useVideoPlayerStore.getState().detachEmbed("e1");
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    const resumeAt = useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession(), "social");
    expect(resumeAt).toBeCloseTo(22);
    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(false);
    expect(state.detailOpen).toBe(false);
    expect(state.playing).toBe(false);
    expect(useVideoPlayerStore.getState().resumeFor("e1")).toBeNull();
  });
});

describe("多条视频会话隔离（P0-2）", () => {
  beforeEach(() => {
    useVideoPlayerStore.getState().close();
  });

  it("另一条条目挂载不顶掉在播 / 浮起会话，也不清 manual/playing", () => {
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "a1", src: "/api/a" }), "social");
    useVideoPlayerStore.getState().markManual("a1");
    useVideoPlayerStore.getState().reportPlay("a1");
    useVideoPlayerStore.getState().reportTimeUpdate(10, 120, "a1");

    // 同视图挂载第二条视频：不得合并 / 替换 A 的会话
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "b1", src: "/api/b" }), "social");

    const state = useVideoPlayerStore.getState();
    expect(state.session?.entryId).toBe("a1");
    expect(state.session?.src).toBe("/api/a");
    expect(state.manual).toBe(true);
    expect(state.playing).toBe(true);
    expect(state.floating).toBe(false);
  });

  it("detachEmbed / floatEmbed 先校验归属：非本条会话不动全局状态", () => {
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "a1" }), "social");
    useVideoPlayerStore.getState().markManual("a1");
    useVideoPlayerStore.getState().reportPlay("a1");
    useVideoPlayerStore.getState().reportTimeUpdate(10, 120, "a1");

    // B 条目卸载 / 滚出：会话归属是 A，必须忽略
    useVideoPlayerStore.getState().detachEmbed("b1");
    let state = useVideoPlayerStore.getState();
    expect(state.session?.entryId).toBe("a1");
    expect(state.floating).toBe(false);

    useVideoPlayerStore.getState().floatEmbed("b1");
    state = useVideoPlayerStore.getState();
    expect(state.session?.entryId).toBe("a1");
    expect(state.floating).toBe(false);
  });

  it("report / 回填方法按 entryId 门控：非本条写入被忽略", () => {
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "a1", mpd: "<A/>" }), "social");

    useVideoPlayerStore.getState().reportPlay("b1");
    expect(useVideoPlayerStore.getState().playing).toBe(false);
    useVideoPlayerStore.getState().markManual("b1");
    expect(useVideoPlayerStore.getState().manual).toBe(false);

    useVideoPlayerStore.getState().setSource("/api/b", "b1");
    expect(useVideoPlayerStore.getState().session?.src).toBe("/api/video/e1");

    useVideoPlayerStore.getState().setDash("<B/>", "b1");
    expect(useVideoPlayerStore.getState().session?.mpd).toBe("<A/>");

    useVideoPlayerStore.getState().reportKind("bili-progressive", "b1");
    expect(useVideoPlayerStore.getState().session?.kind).toBe("direct");
  });

  it("同条目合并保留已有 returnHref（新会话 undefined 不覆盖）", () => {
    useVideoPlayerStore
      .getState()
      .attachEmbed(
        makeSession({ entryId: "a1", returnHref: "/favorites/a1" }),
        "social",
      );
    // 重新挂载同一条目，新会话没带 returnHref
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "a1" }), "social");

    expect(useVideoPlayerStore.getState().session?.returnHref).toBe(
      "/favorites/a1",
    );
  });

  it("合成宿主（favorite: 前缀）播完跳过已读上报，避免 404", () => {
    vi.mocked(updateEntryReadStatus).mockClear();
    vi.mocked(markReadCompleteOnce).mockClear();
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "favorite:fav1" }), "social");
    useVideoPlayerStore.getState().reportEnded("favorite:fav1");

    expect(updateEntryReadStatus).not.toHaveBeenCalled();
    expect(markReadCompleteOnce).not.toHaveBeenCalled();
  });

  it("兜底 returnHref 的未读档位读取 UI 设置，与真实路由一致", () => {
    vi.mocked(getUISettings).mockReturnValue({
      unreadOnly: false,
    } as ReturnType<typeof getUISettings>);
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "a1" }), "social");
    expect(useVideoPlayerStore.getState().session?.returnHref).toContain(
      "unread=false",
    );

    useVideoPlayerStore.getState().close();
    vi.mocked(getUISettings).mockReturnValue({
      unreadOnly: true,
    } as ReturnType<typeof getUISettings>);
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "a1" }), "social");
    expect(useVideoPlayerStore.getState().session?.returnHref).toContain(
      "unread=true",
    );
  });
});

describe("空闲态会话替换（N1/N2）", () => {
  beforeEach(() => {
    useVideoPlayerStore.getState().close();
  });

  it("空闲会话允许另一条条目挂载替换；活跃态仍拒绝顶替", () => {
    // A 先挂载，未手动点播、未在播 → 空闲会话
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "idle-a" }), "social");

    // B 挂载：空闲会话被替换，返回 0
    const resume = useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "b" }), "social");
    expect(resume).toBe(0);
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("b");

    // B 手动点播并在播 → 活跃态
    useVideoPlayerStore.getState().markManual("b");
    useVideoPlayerStore.getState().reportPlay("b");
    // C 挂载：活跃 B 不被顶掉
    const blocked = useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "c" }), "social");
    expect(blocked).toBe(0);
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("b");
    expect(useVideoPlayerStore.getState().manual).toBe(true);
    expect(useVideoPlayerStore.getState().playing).toBe(true);
  });

  it("浮起（floating）状态同样视为活跃，拒绝异条目顶替", () => {
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "a" }), "social");
    useVideoPlayerStore.getState().markManual("a");
    useVideoPlayerStore.getState().reportPlay("a");
    useVideoPlayerStore.getState().reportTimeUpdate(9, 120, "a");
    useVideoPlayerStore.getState().detachEmbed("a");
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "c" }), "social");
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("a");
  });

  it("详情打开（detailOpen）状态同样视为活跃，拒绝异条目顶替", () => {
    useVideoPlayerStore
      .getState()
      .attachDetail(makeSession({ entryId: "a" }), "video");

    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "c" }), "social");
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("a");
    expect(useVideoPlayerStore.getState().detailOpen).toBe(true);
  });
});

describe("显式点播接管（takeoverByUser）", () => {
  beforeEach(() => {
    useVideoPlayerStore.getState().close();
  });

  it("异条目显式点播：关闭旧浮起会话，新条目登记并标记手动点播", () => {
    // A 手动点播在播并浮起小窗
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "a1" }), "social");
    useVideoPlayerStore.getState().markManual("a1");
    useVideoPlayerStore.getState().reportPlay("a1");
    useVideoPlayerStore.getState().reportTimeUpdate(10, 120, "a1");
    useVideoPlayerStore.getState().detachEmbed("a1");
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    // 用户在另一条可见视频上显式点播接管
    useVideoPlayerStore
      .getState()
      .takeoverByUser(makeSession({ entryId: "b1", src: "/api/b" }), "social");

    let state = useVideoPlayerStore.getState();
    expect(state.session?.entryId).toBe("b1");
    expect(state.manual).toBe(true);
    expect(state.floating).toBe(false);
    // 合并瞬间不沿用旧 playing：真实起播由 onPlay 上报
    expect(state.playing).toBe(false);

    // 真实起播后上报在播
    useVideoPlayerStore.getState().reportPlay("b1");
    state = useVideoPlayerStore.getState();
    expect(state.playing).toBe(true);
  });

  it("同条目显式点播：浮起小窗让位交回内嵌，保留手动标记与续播位置", () => {
    useVideoPlayerStore
      .getState()
      .attachEmbed(makeSession({ entryId: "a1" }), "social");
    useVideoPlayerStore.getState().markManual("a1");
    useVideoPlayerStore.getState().reportPlay("a1");
    useVideoPlayerStore.getState().reportTimeUpdate(18, 120, "a1");
    useVideoPlayerStore.getState().detachEmbed("a1");
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    const resumeAt = useVideoPlayerStore
      .getState()
      .takeoverByUser(makeSession({ entryId: "a1" }), "social");

    const state = useVideoPlayerStore.getState();
    expect(resumeAt).toBeCloseTo(18);
    expect(state.floating).toBe(false);
    expect(state.manual).toBe(true);
    expect(state.session?.entryId).toBe("a1");
  });
});

describe("详情宿主续播口径（P3-5）", () => {
  beforeEach(() => {
    useVideoPlayerStore.getState().close();
  });

  it("详情面板续播回挂：detailOpen 置位，暂停 / 播完不清手动标记；离开再次浮起", () => {
    // 小窗接管 A（手动在播）
    useVideoPlayerStore.getState().attachEmbed(makeSession(), "article");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(15, 120);
    useVideoPlayerStore.getState().detachEmbed("e1");
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    // 点回详情面板（detailHost=true）：合并回挂，手动标记保留
    useVideoPlayerStore.getState().attachEmbed(makeSession(), "article", true);
    const state = useVideoPlayerStore.getState();
    expect(state.detailOpen).toBe(true);
    expect(state.floating).toBe(false);
    expect(state.manual).toBe(true);

    // 续播期间的暂停事件不清除手动标记（详情态）
    useVideoPlayerStore.getState().reportPause("e1");
    expect(useVideoPlayerStore.getState().manual).toBe(true);

    // 恢复在播后离开详情：再次浮起小窗
    useVideoPlayerStore.getState().reportPlay("e1");
    useVideoPlayerStore.getState().detachEmbed("e1");
    expect(useVideoPlayerStore.getState().floating).toBe(true);
  });

  it("列表卡片（detailHost=false）续播回挂：detailOpen=false，暂停仍按空闲会话复位手动标记", () => {
    useVideoPlayerStore.getState().attachEmbed(makeSession(), "social");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(15, 120);
    useVideoPlayerStore.getState().detachEmbed("e1");

    useVideoPlayerStore.getState().attachEmbed(makeSession(), "social", false);
    expect(useVideoPlayerStore.getState().detailOpen).toBe(false);
    useVideoPlayerStore.getState().reportPause("e1");
    expect(useVideoPlayerStore.getState().manual).toBe(false);
  });
});

function makeEntry(overrides: Partial<Entry> = {}): Entry {
  return {
    id: "e9",
    feedId: "f9",
    title: "  标题  ",
    url: "https://x.com/a.mp4",
    read: true,
    starred: false,
    muted: false,
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...overrides,
  };
}

function makeFeed(overrides: Partial<Feed> = {}): Feed {
  return {
    id: "f9",
    title: "  频道  ",
    url: "https://x.com",
    type: "video",
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...overrides,
  };
}

describe("buildVideoSession", () => {
  it("从 Entry / Feed 构造会话描述", () => {
    const entry = makeEntry();
    const feed = makeFeed();
    const session = buildVideoSession({
      entry,
      feed,
      kind: "direct",
      src: "/v/e9",
      poster: "/p.jpg",
    });
    expect(session).toMatchObject({
      entryId: "e9",
      feedId: "f9",
      title: "标题",
      feedTitle: "频道",
      kind: "direct",
      src: "/v/e9",
      poster: "/p.jpg",
      resumeAt: 0,
    });
  });

  it("携带订阅源图标路径（小窗来源行用）", () => {
    const session = buildVideoSession({
      entry: makeEntry(),
      feed: makeFeed({ iconPath: "icon.png" }),
      kind: "direct",
    });
    expect(session.feedIconPath).toBe("icon.png");
  });
});

describe("无缝舞台桥（LivePlayerHooks / handBackToHost）", () => {
  beforeEach(() => {
    registerLivePlayerHooks(null);
    useVideoPlayerStore.getState().close();
  });
  afterEach(() => {
    registerLivePlayerHooks(null);
    useVideoPlayerStore.getState().close();
  });

  it("合并同条目时共享实例仍在播：保留 playing，不误报暂停", () => {
    const hooks = { isPlaying: vi.fn(() => true), pause: vi.fn() };
    registerLivePlayerHooks(hooks);
    const store = useVideoPlayerStore.getState();
    store.attachDetail(makeSession({ entryId: "e9" }), "video");
    store.markManual();
    store.reportPlay();
    store.detachDetail();
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    store.attachDetail(makeSession({ entryId: "e9" }), "video");
    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(false);
    expect(state.playing).toBe(true);
    expect(hooks.isPlaying).toHaveBeenCalledWith("e9");
  });

  it("无舞台探针（旧口径）：合并同条目时 playing 重置为 false", () => {
    const store = useVideoPlayerStore.getState();
    store.attachDetail(makeSession({ entryId: "e9" }), "video");
    store.markManual();
    store.reportPlay();
    store.detachDetail();

    store.attachDetail(makeSession({ entryId: "e9" }), "video");
    expect(useVideoPlayerStore.getState().playing).toBe(false);
  });

  it("关闭小窗先暂停共享媒体实例，再清空会话", () => {
    const pause = vi.fn();
    registerLivePlayerHooks({ isPlaying: () => false, pause });
    const store = useVideoPlayerStore.getState();
    store.attachDetail(makeSession({ entryId: "e9" }), "video");
    store.markManual();
    store.reportPlay();
    store.detachDetail();

    store.close();
    expect(pause).toHaveBeenCalledWith("e9");
    expect(useVideoPlayerStore.getState().session).toBeNull();
    expect(useVideoPlayerStore.getState().floating).toBe(false);
  });

  it("handBackToHost 仅把浮起中的同条目会话交回宿主，保留会话与进度", () => {
    const store = useVideoPlayerStore.getState();
    store.attachDetail(makeSession({ entryId: "e9" }), "video");
    store.markManual();
    store.reportPlay();
    store.reportTimeUpdate(42, 120);
    store.detachDetail();
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    // 异条目不动
    store.handBackToHost("other");
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    store.handBackToHost("e9");
    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(false);
    expect(state.session?.entryId).toBe("e9");
    expect(state.currentTime).toBe(42);
    // 已在宿主态时再调无副作用
    store.handBackToHost("e9");
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("e9");
  });
});

describe("P2-3 异条目替换 / 清空旧会话前统一暂停共享播放器 + 详情事件门控", () => {
  let pause = vi.fn((_entryId: string) => {});
  beforeEach(() => {
    useVideoPlayerStore.getState().close();
    pause = vi.fn((_entryId: string) => {});
    registerLivePlayerHooks({ isPlaying: () => false, pause });
  });
  afterEach(() => {
    registerLivePlayerHooks(null);
    useVideoPlayerStore.getState().close();
  });

  it("takeoverByUser 异条目显式点播：先暂停旧条目再登记新条目", () => {
    const store = useVideoPlayerStore.getState();
    store.attachEmbed(makeSession({ entryId: "a1" }), "social");
    store.markManual("a1");
    store.reportPlay("a1");
    store.detachEmbed("a1");
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    store.takeoverByUser(makeSession({ entryId: "b1" }), "social");
    expect(pause).toHaveBeenCalledWith("a1");
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("b1");
  });

  it("attachEmbed 空闲旧会话被异条目替换：先暂停旧条目", () => {
    const store = useVideoPlayerStore.getState();
    store.attachEmbed(makeSession({ entryId: "idle-a" }), "social");
    store.attachEmbed(makeSession({ entryId: "b1" }), "social");
    expect(pause).toHaveBeenCalledWith("idle-a");
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("b1");
  });

  it("reportEnded 浮起态清理会话前暂停；非归属条目事件被忽略且不清理当前会话", () => {
    const store = useVideoPlayerStore.getState();
    store.attachEmbed(makeSession({ entryId: "a1" }), "social");
    store.markManual("a1");
    store.reportPlay("a1");
    store.detachEmbed("a1");
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    // 旧条目的结束事件不得清掉当前浮起会话
    store.reportEnded("other");
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("a1");
    expect(useVideoPlayerStore.getState().floating).toBe(true);
    expect(pause).not.toHaveBeenCalled();

    store.reportEnded("a1");
    expect(pause).toHaveBeenCalledWith("a1");
    expect(useVideoPlayerStore.getState().session).toBeNull();
    expect(useVideoPlayerStore.getState().floating).toBe(false);
  });

  it("非浮起卸载的延迟回收也先暂停旧条目", async () => {
    const store = useVideoPlayerStore.getState();
    store.attachEmbed(makeSession({ entryId: "idle-a" }), "social");
    store.detachEmbed("idle-a");
    await flushPendingVideoClear();
    expect(pause).toHaveBeenCalledWith("idle-a");
    expect(useVideoPlayerStore.getState().session).toBeNull();
  });

  it("会话已清空时带 entryId 的迟到事件不再写回 store", () => {
    const store = useVideoPlayerStore.getState();
    store.attachEmbed(makeSession({ entryId: "a1" }), "social");
    store.close();
    store.reportPlay("a1");
    store.reportTimeUpdate(88, 120, "a1");
    const state = useVideoPlayerStore.getState();
    expect(state.playing).toBe(false);
    expect(state.currentTime).toBe(0);
  });

  it("setFeedMeta 只在归属条目当前会话上补写订阅标题 / 图标", () => {
    const store = useVideoPlayerStore.getState();
    store.attachEmbed(makeSession({ entryId: "a1", feedTitle: "" }), "social");
    store.setFeedMeta("晚到频道", "late.png", "other");
    expect(useVideoPlayerStore.getState().session?.feedTitle).toBe("");
    store.setFeedMeta("晚到频道", "late.png", "a1");
    expect(useVideoPlayerStore.getState().session?.feedTitle).toBe("晚到频道");
    expect(useVideoPlayerStore.getState().session?.feedIconPath).toBe("late.png");
  });
});
