import { useCallback, useEffect, useRef, useState, type RefObject } from "react";

interface UseBottomScrollBlankOptions {
  /** 详情页等内部元素滚动容器；列表页也可传滚动节点。 */
  scrollRef: RefObject<HTMLElement | null>;
  /** 页面整体（document）滚动时（移动端文档流），按 window / document 量高度。 */
  documentScroll?: boolean;
  /** 还有下一页时不加留白（触底还要继续加载）。 */
  hasNextPage?: boolean;
  /** 内容变化信号（如条目 id 列表）；变化时重新量一次。 */
  depsKey?: string;
  ratio?: number;
  enabled?: boolean;
}

/**
 * 列表 / 详情页「滑到底还能再滑出约 40% 视口留白」的通用实现。
 * 与 useScrollMarkRead 的底部留白口径一致：只有内容自然超出一屏、且没有下一页时才生效，
 * 短内容不制造多余滚动条；已加上的留白会先从 scrollHeight 中扣除，避免自反馈。
 */
export function useBottomScrollBlank({
  scrollRef,
  documentScroll = false,
  hasNextPage = false,
  depsKey = "",
  ratio = 0.4,
  enabled = true,
}: UseBottomScrollBlankOptions): number {
  const blankRef = useRef(0);
  const [layout, setLayout] = useState({
    viewportHeight: 0,
    naturalContentOverflows: false,
  });

  const measure = useCallback(() => {
    const el = scrollRef.current;
    if (!el) return;
    const viewportHeight = documentScroll
      ? document.documentElement.clientHeight || window.innerHeight
      : el.clientHeight || el.getBoundingClientRect().height;
    const scrollHeight = documentScroll
      ? Math.max(
          document.documentElement.scrollHeight,
          document.body.scrollHeight,
        )
      : el.scrollHeight;
    const naturalScrollHeight = Math.max(0, scrollHeight - blankRef.current);
    const naturalContentOverflows = naturalScrollHeight > viewportHeight + 1;
    setLayout((current) => {
      if (
        current.viewportHeight === viewportHeight &&
        current.naturalContentOverflows === naturalContentOverflows
      ) {
        return current;
      }
      return { viewportHeight, naturalContentOverflows };
    });
  }, [documentScroll, scrollRef]);

  useEffect(() => {
    const el = scrollRef.current;
    if (!el) return;

    measure();
    const handleResize = () => measure();
    window.addEventListener("resize", handleResize);

    let resizeObserver: ResizeObserver | null = null;
    if (typeof ResizeObserver !== "undefined") {
      resizeObserver = new ResizeObserver(measure);
      // 直接子节点变化（加载态 → 正文、活动卡片增删）时重挂观察
      const observeChildren = () => {
        if (!resizeObserver) return;
        resizeObserver.disconnect();
        resizeObserver.observe(el);
        for (const child of Array.from(el.children)) {
          resizeObserver.observe(child);
        }
      };
      observeChildren();
      if (typeof MutationObserver !== "undefined") {
        const mutationObserver = new MutationObserver(() => {
          observeChildren();
          measure();
        });
        mutationObserver.observe(el, { childList: true });
        return () => {
          resizeObserver?.disconnect();
          mutationObserver.disconnect();
          window.removeEventListener("resize", handleResize);
        };
      }
    }

    return () => {
      resizeObserver?.disconnect();
      window.removeEventListener("resize", handleResize);
    };
  }, [depsKey, measure, scrollRef]);

  const blank =
    enabled && !hasNextPage && layout.naturalContentOverflows
      ? Math.round(layout.viewportHeight * ratio)
      : 0;
  // 渲染期同步给 measure 扣除，避免留白把自己算进自然高度。
  blankRef.current = blank;
  return blank;
}
