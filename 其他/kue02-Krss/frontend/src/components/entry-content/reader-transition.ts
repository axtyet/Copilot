/**
 * 第三栏（正文区）的转场常量 —— 对齐 Nextflux
 * `docs/references/nextflux/src/components/ArticleView/ArticleView.jsx`。
 *
 * 当前语义（每档都「整块推入」）：
 *   - 首次（null → 有 id）：外层整块按方向推入（right → x 100vw；bottom → y 100%）；
 *   - 切换（有 id A → 有 id B）：**内层**按方向整块推入（right → x 100%；bottom → y 100%，
 *     用 pane 相对百分比，不走 100vw；旧块反向 -100% 退出，新旧同时一进一出）；
 *   - 关闭（有 id → null）：外层按方向滑出；
 *   - 同 id / null → null：无转场；
 *   - `none` 档 / `reduceMotion`：两层都不位移、duration 0，选中/切换即瞬时。
 *
 * 数值（推进外层）：
 *   initial right { opacity: 1, x: "100vw" } → animate { opacity: 1, x: 0, scale: 1 }，
 *     exit 有 id 时 { opacity: 1, x: "100vw", scale: 1 }；
 *     transition { duration: 0.5, type: "spring", bounce: 0, ease: "easeInOut" }。
 *   bottom 同构，改走 y: "100%"。
 *   内层换文章：initial { x/y: "100%" } → animate { x: 0, y: 0, opacity: 1 }，
 *     exit { x/y: "-100%" }，`mode="popLayout"`。
 *   `SLIDE_*` 保留为历史常量（不再被组件消费，旧版内层上下 50px 滑动）。
 */

export type ReaderTransitionKind = "push" | "slide" | "close" | "none";

/** 外层推进的 key：只看「有没有选中」，不看具体是哪篇（与 Nextflux 的 key={articleId ? "content" : "empty"} 同语义） */
export function pushPaneKey(entryId: string | null): "content" | "empty" {
  return entryId ? "content" : "empty";
}

/** 内层滑动的 key：具体条目 id（与 Nextflux 的 key={articleId} 同语义） */
export function slideContentKey(entryId: string | null): string | null {
  return entryId;
}

/**
 * 由「上一次选中的 id → 这一次选中的 id」判定触发哪套转场。
 * 供单测与文档使用；组件里实际靠 AnimatePresence 的 key 切换自然触发，
 * 这里的判定保证语义与 Nextflux 一致：
 *   首次（null → 有值）= push；切换（A → B）= slide；关闭（有值 → null）= close。
 */
export function resolveReaderTransition(
  prevEntryId: string | null,
  nextEntryId: string | null,
): ReaderTransitionKind {
  if (prevEntryId === nextEntryId) return "none";
  if (prevEntryId == null && nextEntryId != null) return "push";
  if (prevEntryId != null && nextEntryId == null) return "close";
  return "slide";
}

/** 推进（外层）的 transition —— 抄自 ArticleView.jsx L168-173 */
export const PUSH_TRANSITION = {
  duration: 0.5,
  type: "spring",
  bounce: 0,
  ease: "easeInOut",
} as const;

/** 滑动（内层）的 transition —— 抄自 ArticleView.jsx L202（bounce: 0, ease: "easeInOut"） */
export const SLIDE_TRANSITION = {
  bounce: 0,
  ease: "easeInOut",
} as const;

/** 推进（外层）的 initial/exit —— 抄自 ArticleView.jsx L155-159（initial）与 L161-167（exit） */
export const PUSH_INITIAL = { opacity: 1, x: "100vw" } as const;
export const PUSH_ANIMATE = { opacity: 1, x: 0, scale: 1 } as const;
export const PUSH_EXIT_WITH_ENTRY = { opacity: 1, x: "100vw", scale: 1 } as const;

/* ------------------------------------------------------------------ *
 * 实验布局批：正文推入方向（right 从右 / bottom 从下）。
 * bottom 档整块从下方 100% 高度推上来（translateY 100% → 0），退出滑回下方。
 * 这里保持与 useUISettings 的 ArticlePushDirection 同构，但故意不反向依赖 hook。
 * ------------------------------------------------------------------ */
export type ReaderPushDirection = "right" | "bottom" | "down" | "none";

/** 推进（外层）bottom 方向 —— initial 在下方 100% */
export const PUSH_INITIAL_BOTTOM = { opacity: 1, y: "100%" } as const;
export const PUSH_ANIMATE_BOTTOM = { opacity: 1, y: 0, scale: 1 } as const;
export const PUSH_EXIT_BOTTOM = { opacity: 1, y: "100%", scale: 1 } as const;

/* ------------------------------------------------------------------ *
 * none 档（用户新增：「无」）：不做任何转场，选中即瞬时显示 / 切换。
 * 位移为空对象 = 没有任何可动画的属性，配合 duration 0 就是一帧到位。
 * ------------------------------------------------------------------ */
export const PUSH_INITIAL_NONE = {} as const;
export const PUSH_ANIMATE_NONE = { opacity: 1 } as const;
export const PUSH_EXIT_NONE = {} as const;

/* ------------------------------------------------------------------ *
 * 换文章时**内层**的整块推入 —— 用 pane 相对百分比（100%），不是视口 100vw。
 * 内层处在一个固定尺寸的内容 pane 里，用 vw 会跑太远；两个 pane 同时一进一出
 * （进 x/y:100% → 0，出 0 → x/y:-100%），因此每次切换都是完整的整块推入，没有空白停顿。
 * down（内联合列）/ none（无动画）不整块推入。
 * ------------------------------------------------------------------ */
export const INNER_PUSH_ANIMATE = { x: 0, y: 0, opacity: 1 } as const;
export const INNER_PUSH_INITIAL_RIGHT = { x: "100%" } as const;
export const INNER_PUSH_EXIT_RIGHT = { x: "-100%" } as const;
export const INNER_PUSH_INITIAL_BOTTOM = { y: "100%" } as const;
export const INNER_PUSH_EXIT_BOTTOM = { y: "-100%" } as const;

/*
 * down 档（条目栏与正文栏合为一列，正文接在列表末尾）里正文是**文档流内联**的，
 * 不走这套整块推入；这里给它与 bottom 相同的数值，只为让类型闭合、
 * 万一被复用（例如窗口很窄时退回浮层）也有个合理默认。
 */
export function pushInitialFor(direction: ReaderPushDirection) {
  if (direction === "none") return PUSH_INITIAL_NONE;
  return direction === "right" ? PUSH_INITIAL : PUSH_INITIAL_BOTTOM;
}
export function pushAnimateFor(direction: ReaderPushDirection) {
  if (direction === "none") return PUSH_ANIMATE_NONE;
  return direction === "right" ? PUSH_ANIMATE : PUSH_ANIMATE_BOTTOM;
}
export function pushExitFor(direction: ReaderPushDirection) {
  if (direction === "none") return PUSH_EXIT_NONE;
  return direction === "right" ? PUSH_EXIT_WITH_ENTRY : PUSH_EXIT_BOTTOM;
}

/**
 * 换文章时内层的整块推入（right 从右 / bottom 从下）。
 * 返回空对象表示该方向不做整块推入（down 走内联合列、none 无动画）。
 */
export function innerPushInitialFor(direction: ReaderPushDirection) {
  if (direction === "right") return INNER_PUSH_INITIAL_RIGHT;
  if (direction === "bottom") return INNER_PUSH_INITIAL_BOTTOM;
  return {};
}
export function innerPushExitFor(direction: ReaderPushDirection) {
  if (direction === "right") return INNER_PUSH_EXIT_RIGHT;
  if (direction === "bottom") return INNER_PUSH_EXIT_BOTTOM;
  return {};
}

/** 滑动（内层）的 initial/animate/exit —— 抄自 ArticleView.jsx L193（initial）L194-200（animate）L201（exit） */
export const SLIDE_INITIAL = { y: 50, opacity: 0 } as const;
/** 内层 animate 里 opacity 单独 delay 0.05 —— 抄自 ArticleView.jsx L197-199 */
export const SLIDE_ANIMATE_OPACITY_DELAY = 0.05;
export const SLIDE_ANIMATE = { y: 0, opacity: 1 } as const;
export const SLIDE_EXIT = { y: -50, opacity: 0 } as const;
