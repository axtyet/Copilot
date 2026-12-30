import { useCallback, useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { useTranslation } from "react-i18next";
import { cn } from "@/lib/utils";
import { useUpdateCheckStore } from "@/stores/update-check-store";
import { ToCommentsIcon } from "@/components/comments/comments-icons";

interface BackToTopButtonProps {
  scrollNode: HTMLDivElement;
  threshold?: number;
}

/** 评论区根节点标记：宿主内置评论区的 section 自带该 data-slot。 */
const COMMENT_ROOT_SELECTOR = '[data-slot="entry.comments"]';

/**
 * 自动发现当前滚动容器内的评论区根节点。
 *
 * 评论挂载点只需渲染 `EntryCommentSlot`（宿主内置评论区自带 `data-slot="entry.comments"`），
 * 不需要任何页面手传 ref / 登记评论节点；新增加评论挂载点会自动接入两段式回到顶部。
 * 没有评论区的详情页（或回落到旧 iframe 兼容通道时）返回 null，按钮保持原单段式行为。
 */
function useCommentRoot(scrollNode: HTMLElement): HTMLElement | null {
  const [root, setRoot] = useState<HTMLElement | null>(() =>
    scrollNode.querySelector<HTMLElement>(COMMENT_ROOT_SELECTOR),
  );

  useEffect(() => {
    const sync = () => {
      const next = scrollNode.querySelector<HTMLElement>(COMMENT_ROOT_SELECTOR);
      setRoot((prev) => (prev === next ? prev : next));
    };
    sync();
    if (typeof MutationObserver === "undefined") return;
    const observer = new MutationObserver(sync);
    observer.observe(scrollNode, { childList: true, subtree: true });
    return () => observer.disconnect();
  }, [scrollNode]);

  return root;
}

type Stage = "stage1" | "stage2";
type Pending = "comments" | "page" | null;

/** 页面顶部阈值（与 useEntryContentScroll 口径一致）。 */
const TOP_THRESHOLD = 48;
const ARRIVE_EPSILON = 4;
const COMMENT_RESERVE = 12;

function prefersReducedMotion(): boolean {
  return (
    typeof window !== "undefined" &&
    typeof window.matchMedia === "function" &&
    window.matchMedia("(prefers-reduced-motion: reduce)").matches
  );
}

export function BackToTopButton({
  scrollNode,
  threshold = 300,
}: BackToTopButtonProps) {
  const { t } = useTranslation();
  // 右下角挂着版本更新提示时让上去一层：两者都贴 right/bottom，
  // toast 是 pointer-events-auto 的实体卡片，压着就等于点不到。
  const hasUpdateToast = useUpdateCheckStore((state) => state.toastVisible);

  const [legacyVisible, setLegacyVisible] = useState(false);
  const commentRoot = useCommentRoot(scrollNode);
  const hasComments = Boolean(commentRoot);
  const [stage, setStage] = useState<Stage>("stage1");
  const [pending, setPending] = useState<Pending>(null);
  const [rootOutOfView, setRootOutOfView] = useState(false);
  const [atTop, setAtTop] = useState(false);

  const stageRef = useRef<Stage>(stage);
  const pendingRef = useRef<Pending>(pending);
  const pendingTargetRef = useRef<number | null>(null);
  const trackedRootRef = useRef<HTMLElement | null>(null);
  const rafRef = useRef<number | null>(null);

  const updateStage = useCallback((next: Stage) => {
    if (stageRef.current === next) return;
    stageRef.current = next;
    setStage(next);
  }, []);

  const updatePending = useCallback((next: Pending) => {
    if (pendingRef.current === next) return;
    pendingRef.current = next;
    setPending(next);
  }, []);

  const getViewportBounds = useCallback(() => {
    const rect = scrollNode.getBoundingClientRect();
    return { top: rect.top, bottom: rect.bottom };
  }, [scrollNode]);

  const measure = useCallback(() => {
    const root = commentRoot;
    if (trackedRootRef.current !== root) {
      // 切换条目 / 评论区重新挂载：阶段与在途目标复位，按新评论根重新量一次。
      trackedRootRef.current = root;
      updateStage("stage1");
      updatePending(null);
      pendingTargetRef.current = null;
    }

    if (!root) {
      setLegacyVisible(scrollNode.scrollTop > threshold);
      return;
    }

    const scrollTop = scrollNode.scrollTop;
    const bounds = getViewportBounds();
    const top = scrollTop < TOP_THRESHOLD;

    setAtTop((prev) => (prev === top ? prev : top));
    if (top) {
      updatePending(null);
      pendingTargetRef.current = null;
      updateStage("stage1");
    }

    const rect = root.getBoundingClientRect();
    const out = rect.top < bounds.top;
    setRootOutOfView((prev) => (prev === out ? prev : out));
    setLegacyVisible(false);

    const currentPending = pendingRef.current;
    if (currentPending === "comments") {
      const target = pendingTargetRef.current;
      if (target != null && Math.abs(scrollTop - target) <= ARRIVE_EPSILON) {
        pendingTargetRef.current = null;
        updatePending(null);
        updateStage("stage2");
      }
      return;
    }
    if (currentPending === "page") {
      if (top) {
        pendingTargetRef.current = null;
        updatePending(null);
      }
      return;
    }
    if (stageRef.current === "stage2" && !top) {
      // 手动滚动离开评论区范围（整体滚到视口上方或下方）→ 回 stage1。
      const leftRange = rect.bottom <= bounds.top || rect.top >= bounds.bottom;
      if (leftRange) updateStage("stage1");
    }
  }, [
    commentRoot,
    getViewportBounds,
    scrollNode,
    threshold,
    updatePending,
    updateStage,
  ]);

  const scheduleMeasure = useCallback(() => {
    if (rafRef.current != null) return;
    if (typeof window === "undefined" || typeof window.requestAnimationFrame !== "function") {
      setTimeout(measure, 0);
      return;
    }
    rafRef.current = window.requestAnimationFrame(() => {
      rafRef.current = null;
      measure();
    });
  }, [measure]);

  useEffect(() => {
    scrollNode.addEventListener("scroll", scheduleMeasure, { passive: true });
    scheduleMeasure();
    return () => {
      scrollNode.removeEventListener("scroll", scheduleMeasure);
      if (rafRef.current != null && typeof window !== "undefined" && window.cancelAnimationFrame) {
        window.cancelAnimationFrame(rafRef.current);
        rafRef.current = null;
      }
    };
  }, [scrollNode, scheduleMeasure]);

  // 评论区头部滚过滚动视口上沿 / 重新进入时更新显隐；滚动监听为主，IO 只做布局变化时的补触发。
  useEffect(() => {
    if (!commentRoot) return;
    // 评论根切换后补一次量测（measure 内负责阶段复位）；IO 只做布局变化时的补触发。
    scheduleMeasure();
    if (typeof IntersectionObserver === "undefined") return;
    const observer = new IntersectionObserver(() => scheduleMeasure());
    observer.observe(commentRoot);
    return () => observer.disconnect();
  }, [commentRoot, scheduleMeasure]);

  // 平滑滚动中途用户滚轮 / 触摸 / 拖拽：取消阶段切换，保持当前阶段。
  useEffect(() => {
    if (!pending) return;
    const cancelPending = () => {
      pendingTargetRef.current = null;
      updatePending(null);
    };
    window.addEventListener("wheel", cancelPending, { passive: true });
    window.addEventListener("touchstart", cancelPending, { passive: true });
    window.addEventListener("pointerdown", cancelPending, { passive: true });
    return () => {
      window.removeEventListener("wheel", cancelPending);
      window.removeEventListener("touchstart", cancelPending);
      window.removeEventListener("pointerdown", cancelPending);
    };
  }, [pending, updatePending]);

  const hidden = hasComments
    ? atTop || (stage === "stage1" && !rootOutOfView && pending !== "comments")
    : !legacyVisible;

  const handleClick = () => {
    const reduce = prefersReducedMotion();
    const behavior: ScrollBehavior = reduce ? "auto" : "smooth";
    const root = commentRoot;

    if (!root) {
      scrollNode.scrollTo({ top: 0, behavior });
      return;
    }

    if (stage === "stage1") {
      const bounds = getViewportBounds();
      const target = Math.max(
        0,
        root.getBoundingClientRect().top - bounds.top + scrollNode.scrollTop - COMMENT_RESERVE,
      );
      pendingTargetRef.current = target;
      updatePending("comments");
      scrollNode.scrollTo({ top: target, behavior });
      if (reduce) {
        pendingTargetRef.current = null;
        updatePending(null);
        updateStage("stage2");
      }
      return;
    }

    pendingTargetRef.current = 0;
    updatePending("page");
    scrollNode.scrollTo({ top: 0, behavior });
    if (reduce) {
      pendingTargetRef.current = null;
      updatePending(null);
      updateStage("stage1");
      setAtTop(true);
    }
  };

  const label = hasComments
    ? stage === "stage2"
      ? t("comments.back_to_top_page")
      : t("comments.back_to_comments")
    : "Back to top";
  const stageLabel = hidden ? "hidden" : hasComments ? stage : "legacy";

  return createPortal(
    <button
      type="button"
      data-testid="back-to-top-button"
      data-stage={stageLabel}
      onClick={handleClick}
      className={cn(
        "fixed right-4 bottom-[max(2.75rem,calc(env(safe-area-inset-bottom)+0.75rem))] md:right-6 z-30",
        hasUpdateToast ? "md:bottom-32" : "md:bottom-6",
        "flex size-10 items-center justify-center rounded-full",
        "bg-background/80 backdrop-blur border border-border shadow-lg",
        "text-muted-foreground hover:text-foreground hover:bg-background",
        "transition-all duration-300",
        hidden
          ? "opacity-0 translate-y-4 pointer-events-none"
          : "opacity-100 translate-y-0",
      )}
      aria-label={label}
    >
      {hasComments && stage === "stage1" ? (
        <ToCommentsIcon className="size-5" />
      ) : (
        <svg
          className="size-5"
          fill="none"
          stroke="currentColor"
          strokeWidth={2}
          viewBox="0 0 24 24"
        >
          <path strokeLinecap="round" strokeLinejoin="round" d="M5 15l7-7 7 7" />
        </svg>
      )}
    </button>,
    document.body,
  );
}