import { useEffect, useMemo, useRef, type RefObject } from "react";
import {
  buildVideoSession,
  useVideoPlayerStore,
  type VideoSourceKind,
} from "@/stores/video-player-store";
import type { EntryVideoHost } from "@/components/ui/entry-video-context";
import { useVideoScrollRoot } from "@/components/ui/video-scroll-root-context";

/**
 * 判断元素祖先链上是否有被隐藏的容器（`inert` / `aria-hidden="true"`）。
 * 移动端详情滑出后会延迟卸载：期间详情面板被标成 inert，元素并未离开 DOM，
 * 纯 IntersectionObserver 感知不到，这里补一条祖先隐藏判定。
 */
function ancestorIsHidden(node: Element | null): boolean {
  let el: Element | null = node;
  while (el) {
    if (el.hasAttribute("inert")) return true;
    if (el.getAttribute("aria-hidden") === "true") return true;
    el = el.parentElement;
  }
  return false;
}

/**
 * 向上找最近的可滚动祖先（overflow-y: auto / scroll），作为 IntersectionObserver
 * 的 root；面板内滚动时视频滚出面板边界才算离开可视范围。找不到回退 null（视口）。
 */
function isInsideMiniStage(node: Element | null): boolean {
  if (!node) return false;
  // 已落在小窗槽位，或正在从宿主滑向 / 滑出小窗的 FLIP 飞行层里，都算小窗接管中。
  if (
    node.closest(
      "[data-video-stage-mini], [data-video-stage-flight], [data-video-stage-container][data-video-stage-flying]",
    )
  ) {
    return true;
  }
  return false;
}

function findScrollableAncestor(node: Element | null): HTMLElement | null {
  let el: Element | null = node?.parentElement ?? null;
  while (el) {
    const overflowY = getComputedStyle(el).overflowY;
    if (overflowY === "auto" || overflowY === "scroll") {
      return el as HTMLElement;
    }
    el = el.parentElement;
  }
  return null;
}

interface UseEmbeddedVideoHostOptions {
  host: EntryVideoHost | null;
  kind: VideoSourceKind;
  /** 已过代理、可在小窗重载的媒体地址 */
  src?: string;
  poster?: string;
  referer?: string;
  /** 宿主容器 ref（由调用方持有，挂到外层节点上供可视范围观察） */
  containerRef: RefObject<HTMLDivElement | null>;
  /**
   * 宿主槽位是否仍在场（默认 true）。无缝舞台下组件随容器常驻、不随宿主卸载，
   * 宿主卸载时由该信号翻 false 触发 detachEmbed；恢复挂载翻回 true 重新 attachEmbed。
   */
  hostConnected?: boolean;
  /**
   * 舞台判断：本实例是否已由小窗接管（ownerKind === "mini"）。
   * 真实浏览器里 FLIP 飞行期间容器先挂在全局飞行层、还没进小窗槽位 DOM，
   * 必须和飞行层属性一起当作「小窗接管中」，否则暂停兜底会误暂停共享 <video>。
   */
  isMiniOwned?: () => boolean;
  /**
   * 可见性观察目标。舞台模式下传入「宿主槽位」节点（容器被搬进小窗后槽位仍留在原位），
   * 默认观察 containerRef；不能观察已被搬进小窗的 player 容器，否则浮起即误判为可见。
   */
  getVisibilityTarget?: () => HTMLElement | null;
}

/** 宿主槽位至少一半回到可视范围才自动把小窗交回，避免在半屏外/刚露头时就归位。 */
const AUTO_HAND_BACK_VISIBLE_RATIO = 0.5;

/** 该会话状态是否属于「活跃态」：另一条处于活跃态时不允许顶替。 */
function isSessionActive(state: {
  manual: boolean;
  playing: boolean;
  floating: boolean;
  detailOpen: boolean;
}): boolean {
  return state.manual || state.playing || state.floating || state.detailOpen;
}

/**
 * 非视频视图内嵌播放器的小窗接入：
 *
 * - 挂载时把条目描述登记进全局视频 store（`attachEmbed`），卸载 / 条目被切走时
 *   `detachEmbed`（符合口径升起小窗，否则清空会话）；会话与事件全部按 entryId 作用域化，
 *   同视图多条视频互不顶掉；
 * - 另一条活跃占用全局会话时本条不顶掉；会话空闲 / 释放后本 hook 订阅状态补登记，
 *   本地首次点播再做一次懒登记兜底；
 * - IntersectionObserver 观察宿主槽位：滚出可视范围且符合口径时 `floatEmbed` 升起小窗，
 *   宿主槽位滚回 ≥50% 可见且本槽位持有小窗时 `handBackToHost` 自动无缝归位；
 * - 小窗接管本条目时暂停内嵌 `<video>`，避免双声；
 * - 返回挂载时的续播位置（小窗交回宿主续播用）。
 *
 * 宿主为 null（视频详情 VideoDetail 自带登记、或纯展示场景）时不接 store。
 */
export function useEmbeddedVideoHost({
  host,
  kind,
  src,
  poster,
  referer,
  containerRef,
  hostConnected = true,
  isMiniOwned,
  getVisibilityTarget,
}: UseEmbeddedVideoHostOptions) {
  const session = useVideoPlayerStore((s) => s.session);
  const sessionId = session?.entryId ?? null;
  const floating = useVideoPlayerStore((s) => s.floating);
  const manual = useVideoPlayerStore((s) => s.manual);
  const playing = useVideoPlayerStore((s) => s.playing);
  const scrollRoot = useVideoScrollRoot();

  const entryId = host?.entry.id ?? null;
  const hostRef = useRef(host);
  hostRef.current = host;

  const isSelf = entryId !== null && entryId === sessionId;
  // 最新归属镜像：IO 回调等闭包按提交时的 isSelf 判定，归属翻转后要读最新值。
  const isSelfRef = useRef(isSelf);
  isSelfRef.current = isSelf;
  // 最新浮起态镜像：IO 兜底 pause 闭包需要读到最新 floating（同条目浮起时滚出也要暂停内嵌）。
  const floatingRef = useRef(floating);
  floatingRef.current = floating;
  /** 上一轮是否被另一条活跃会话挡住（只有被挡过才在会话释放后补登记，避免关闭后复活）。 */
  const blockedRef = useRef(false);
  /** 最新小窗接管判定镜像（IO / 属性观察回调闭包读取）。 */
  const isMiniOwnedRef = useRef(isMiniOwned);
  isMiniOwnedRef.current = isMiniOwned;

  // 小窗是否正在接管本共享播放器（已搬进小窗槽位，或 FLIP 飞行途中）。
  const miniOwnsSharedPlayer = (node: HTMLElement | null): boolean =>
    isInsideMiniStage(node) || Boolean(isMiniOwnedRef.current?.());

  // 续播位置：挂载时读一次（合并回宿主后 resumeFor 不再提供位置）。
  const resumeAt = useMemo(
    () => (entryId ? useVideoPlayerStore.getState().resumeFor(entryId) ?? 0 : 0),
    [entryId],
  );

  // 最新闭包镜像：effect 依赖只列稳定条目，回调内部走 ref 读最新值，避免地址 / poster
  // 轮换触发 detach → attach 抖动，也不再需要 exhaustive-deps disable。
  const attachToStoreRef = useRef<() => void>(() => {});
  attachToStoreRef.current = () => {
    const current = hostRef.current;
    if (!current) return;
    const sessionDesc = buildVideoSession({
      entry: current.entry,
      feed: current.feed,
      kind,
      src,
      poster,
      referer,
      resumeAt,
      returnHref: current.returnHref,
    });
    useVideoPlayerStore
      .getState()
      .attachEmbed(sessionDesc, current.view ?? "article", current.detail === true);
  };

  // 显式点播接管：构建本条目会话描述并走 store 接管动作（顶替异条目活跃会话 / 同条目让位）。
  const takeoverRef = useRef<() => void>(() => {});
  takeoverRef.current = () => {
    const current = hostRef.current;
    if (!current) return;
    const sessionDesc = buildVideoSession({
      entry: current.entry,
      feed: current.feed,
      kind,
      src,
      poster,
      referer,
      resumeAt,
      returnHref: current.returnHref,
    });
    useVideoPlayerStore
      .getState()
      .takeoverByUser(sessionDesc, current.view ?? "article");
  };

  const retryAttachRef = useRef<() => void>(() => {});
  retryAttachRef.current = () => {
    if (!entryId || isSelf) return;
    const state = useVideoPlayerStore.getState();
    const existing = state.session;
    if (existing && existing.entryId !== entryId && isSessionActive(state)) {
      blockedRef.current = true;
      return;
    }
    if (blockedRef.current) {
      blockedRef.current = false;
      attachToStoreRef.current();
    }
  };

  // 挂载登记 / 卸载注销。条目切换时注销旧条目；会话释放后的补登记由下面的 effect 兜底。
  // 地址（带 token 的代理 URL）轮换、poster / referer 变化不触发 detach → attach 抖动；
  // 新地址走 setSource 回填。
  useEffect(() => {
    if (!entryId || !hostConnected) return;
    blockedRef.current = false;
    attachToStoreRef.current();
    // 同批提交：A 卸载释放会话与 B 挂载落在同一 commit 时，挂载当次读到的可能仍是旧
    // 活跃会话；微任务 / 宏任务兜底再试一次，避免只靠 play 懒登记兜底。
    let cancelled = false;
    const microtask = Promise.resolve().then(() => {
      if (!cancelled) retryAttachRef.current();
    });
    const timer = window.setTimeout(() => {
      if (!cancelled) retryAttachRef.current();
    }, 0);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
      void microtask;
      useVideoPlayerStore.getState().detachEmbed(entryId);
    };
  }, [entryId, hostConnected]);

  // 会话释放后补登记：之前被另一条活跃会话挡住的，等会话空闲 / 清空后补 attach；
  // 自身已是归属方不动作。未被挡过的宿主不在此复活会话（关闭小窗后由挂载 effect 负责）。
  useEffect(() => {
    if (!hostConnected) return;
    retryAttachRef.current();
  }, [entryId, hostConnected, session, floating, manual, playing]);

  // 首次点播懒登记兜底：本地 `<video>` 起播时若仍未登记，补一次 attach（覆盖会话一直
  // 被另一条活跃占用、状态订阅尚未重试到的窄窗口）。视频节点晚到（Suspense 异步挂载）
  // 时跟随容器子树变化补上监听。
  useEffect(() => {
    if (!entryId || !hostConnected || isSelf) return;
    const container = containerRef.current;
    if (!container) return;

    const ensure = () => attachToStoreRef.current();
    let video = container.querySelector("video");
    video?.addEventListener("play", ensure);

    const watcher = new MutationObserver(() => {
      const next = container.querySelector("video");
      if (next && next !== video) {
        video?.removeEventListener("play", ensure);
        video = next;
        video.addEventListener("play", ensure);
      }
    });
    watcher.observe(container, { childList: true, subtree: true });

    return () => {
      watcher.disconnect();
      video?.removeEventListener("play", ensure);
    };
  }, [entryId, hostConnected, isSelf, containerRef]);

  // 媒体地址回填：代理 URL 带登录 token，轮换后 proxiedSrc 变化，把新地址补进会话。
  useEffect(() => {
    if (!entryId || !isSelf || !src) return;
    useVideoPlayerStore.getState().setSource(src, entryId);
  }, [src, isSelf, entryId]);

  // 滚出可视范围 → 升起小窗；宿主槽位滚回可见（≥50%）→ 自动把浮起的小窗交回原位；
  // 卸载 / 切走由 cleanup 的 detachEmbed 兜底。
  // 容器节点晚到（Suspense / 异步渲染）时挂一个 body 级观察器，节点出现后重挂 IO。
  useEffect(() => {
    if (!entryId || !hostConnected) return;
    if (typeof IntersectionObserver === "undefined") return;

    let observer: IntersectionObserver | null = null;
    let attrObserver: MutationObserver | null = null;
    let nodeWatcher: MutationObserver | null = null;

    const resolveTarget = (): HTMLElement | null =>
      (getVisibilityTarget ? getVisibilityTarget() : containerRef.current) ??
      null;

    const attach = (node: HTMLElement) => {
      // 列表真实滚容器优先（scrollSurface.getIntersectionRoot），否则回退最近滚动祖先。
      const contextRoot = scrollRoot?.getIntersectionRoot() ?? null;
      const root = contextRoot ?? findScrollableAncestor(node);
      observer = new IntersectionObserver(
        (entries) => {
          for (const entry of entries) {
            if (!entry.isIntersecting) {
              useVideoPlayerStore.getState().floatEmbed(entryId);
              // 兜底：本条目被异条目活跃会话挡住（非归属），或同条目小窗正浮起接管时，
              // 滚出视口本地 `<video>` 仍在播 → 暂停，避免内嵌播放器屏外继续播（双声）。
              if (
                (!isSelfRef.current || floatingRef.current) &&
                !miniOwnsSharedPlayer(containerRef.current)
              ) {
                const video = containerRef.current?.querySelector("video");
                if (video && !video.paused) video.pause();
              }
            } else if (
              !isInsideMiniStage(node) &&
              entry.intersectionRatio >= AUTO_HAND_BACK_VISIBLE_RATIO
            ) {
              // 原宿主槽位滚回可见：只有本条目会话正浮起、且本槽位就是小窗的持有者时才交回，
              // 其它条目浮起 / 非持有槽位（同条目另有详情或卡片实例）都不得抢回。
              const state = useVideoPlayerStore.getState();
              const ownsMini = isMiniOwnedRef.current
                ? isMiniOwnedRef.current()
                : true;
              if (
                state.floating &&
                state.session?.entryId === entryId &&
                isSelfRef.current &&
                ownsMini
              ) {
                state.handBackToHost(entryId);
              }
            }
          }
        },
        {
          root,
          rootMargin: "0px",
          threshold: [0, AUTO_HAND_BACK_VISIBLE_RATIO],
        },
      );
      observer.observe(node);

      // 移动端详情滑出后延迟卸载：期间祖先被标 inert / aria-hidden，补一次判定。
      attrObserver = new MutationObserver(() => {
        if (ancestorIsHidden(node)) {
          useVideoPlayerStore.getState().floatEmbed(entryId);
          // 兜底暂停口径与 IO 对齐：本条目被异条目活跃会话挡住（非归属），或同条目小窗
          // 正浮起接管时才暂停本地 `<video>`；装饰性 aria-hidden 祖先不得误暂停可见视频。
          if (
            (!isSelfRef.current || floatingRef.current) &&
            !miniOwnsSharedPlayer(containerRef.current)
          ) {
            const video = containerRef.current?.querySelector("video");
            if (video && !video.paused) video.pause();
          }
        }
      });
      attrObserver.observe(node.ownerDocument.body, {
        subtree: true,
        attributes: true,
        attributeFilter: ["inert", "aria-hidden"],
      });
    };

    const current = resolveTarget();
    if (current) {
      attach(current);
    } else {
      nodeWatcher = new MutationObserver(() => {
        const node = resolveTarget();
        if (node) {
          attach(node);
          nodeWatcher?.disconnect();
        }
      });
      nodeWatcher.observe(document.body, { childList: true, subtree: true });
    }

    return () => {
      observer?.disconnect();
      attrObserver?.disconnect();
      nodeWatcher?.disconnect();
    };
  }, [entryId, hostConnected, containerRef, scrollRoot, getVisibilityTarget]);

  // 小窗接管本条目时暂停内嵌播放器，避免双声。
  // 无缝舞台下本实例的容器就是被搬进小窗的那一份（同一个 <video>），不能暂停；
  // 真实浏览器里 FLIP 飞行期间容器还在飞行层（ownerKind 已为 mini），也必须跳过。
  useEffect(() => {
    if (!isSelf || !floating) return;
    const node = containerRef.current;
    if (miniOwnsSharedPlayer(node)) return;
    const video = node?.querySelector("video");
    // 已暂停的实例不重复 pause，避免对未在播的同条目另一实例产生多余暂停调用/事件。
    if (video && !video.paused) video.pause();
  }, [isSelf, floating, containerRef]);

  return { resumeAt, isSelf, takeover: () => takeoverRef.current() };
}
