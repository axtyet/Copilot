/**
 * 通知视图收起后的定位补偿。
 *
 * 通知新样式展开时正文直接撑高外层列表（没有内部滚动容器）。用户读到展开正文中部后
 * 点空白收起，DOM 变矮但滚动容器的 scrollTop 仍停在原来的数值上，视口会留在收起卡片
 * 下方很远的位置（页面仍在「查看全文」时的位置）。收起后把被收起的卡片拉回视口内，
 * 让后续条目自然接在它下面。
 */

function findCard(root: HTMLElement, entryId: string): HTMLElement | null {
  const cards = root.querySelectorAll<HTMLElement>("[data-entry-id]");
  for (const card of cards) {
    if (card.dataset.entryId === entryId) return card;
  }
  return null;
}

function scrollParentOf(root: HTMLElement): HTMLElement | null {
  return (
    root.closest<HTMLElement>('[data-testid="entry-list-viewport"]') ??
    root.closest<HTMLElement>(".entry-list-document")
  );
}

/** 收起多个展开项时，选当前视口里露得最多的那张作为滚动锚点。 */
export function pickNotificationCollapseAnchor(
  root: HTMLElement | null,
  entryIds: Iterable<string>,
): string | null {
  if (!root) return null;
  const scroller = scrollParentOf(root);
  const viewTop = scroller ? scroller.getBoundingClientRect().top : 0;
  const viewBottom = scroller
    ? scroller.getBoundingClientRect().bottom
    : window.innerHeight;
  let bestId: string | null = null;
  let bestVisible = 0;
  for (const entryId of entryIds) {
    const card = findCard(root, entryId);
    if (!card) continue;
    const rect = card.getBoundingClientRect();
    const visible =
      Math.min(rect.bottom, viewBottom) - Math.max(rect.top, viewTop);
    if (visible > bestVisible) {
      bestVisible = visible;
      bestId = entryId;
    }
  }
  return bestId;
}

const REVEAL_OFFSET_PX = 12;

/** 收起后把卡片拉回视口（已在视口内则不动，不打断阅读位置）。 */
export function revealCollapsedNotification(
  root: HTMLElement | null,
  entryId: string,
): void {
  if (!root) return;
  const card = findCard(root, entryId);
  if (!card) return;
  const scroller = scrollParentOf(root);
  if (scroller) {
    const view = scroller.getBoundingClientRect();
    const rect = card.getBoundingClientRect();
    if (rect.top < view.top) {
      scroller.scrollTop += rect.top - view.top - REVEAL_OFFSET_PX;
    } else if (rect.bottom > view.bottom) {
      scroller.scrollTop += rect.bottom - view.bottom + REVEAL_OFFSET_PX;
    }
    return;
  }
  if (typeof window === "undefined") return;
  const rect = card.getBoundingClientRect();
  if (rect.top < 0) {
    window.scrollBy({ top: rect.top - REVEAL_OFFSET_PX });
  } else if (rect.bottom > window.innerHeight) {
    window.scrollBy({
      top: rect.bottom - window.innerHeight + REVEAL_OFFSET_PX,
    });
  }
}