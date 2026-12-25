import type { ReactNode } from "react";
import { AnimatePresence, motion, type Transition, type Variants } from "framer-motion";
import { useUISettingKey } from "@/hooks/useUISettings";
import {
  getMobileEntrySwitchDirection,
  useMobileEntrySwitchDirection,
} from "./mobile-entry-switch";

interface MobileEntryContentSwitchProps {
  /** 当前正文条目 id；从 A 变 B 时两块同时一进一出，不经过空白帧 */
  entryId: string;
  children: ReactNode;
}

/** 与移动端正文面板的 300ms ease-out 同节奏，略短一点；松手后不拖沓，也对得上 iOS 的减速手感 */
const SWITCH_TRANSITION: Transition = {
  duration: 0.28,
  ease: [0.22, 0.61, 0.36, 1],
};

/**
 * 换文章时再读方向：AnimatePresence 的退场块可能复用的是上一帧的 React 元素，
 * 写入 props 的旧方向会出错；放在 variant 函数里，进/退场各自开播那一刻才取值。
 */
const SLIDE_VARIANTS: Variants = {
  enter: () => ({
    y: getMobileEntrySwitchDirection() === "previous" ? "-100%" : "100%",
  }),
  center: { y: 0 },
  exit: () => ({
    y: getMobileEntrySwitchDirection() === "previous" ? "100%" : "-100%",
  }),
};

/**
 * 移动端正文 · 上下篇切换转场。
 *
 * 页边预览拉的是上一篇 / 下一篇，松手后就让两篇像纸页一样顺着同一个方向整屏推过去：
 * - 上一篇（顶部下拉）：新文章从顶部落下，当前文章向下退出；
 * - 下一篇（底部上拉）：新文章从底部升起，当前文章向上退出。
 *
 * 两块都是 `absolute inset-0`，用 transform 一进一出；外层裁切，中途不留空白。
 * 首次从列表点开（`AnimatePresence initial={false}`）不播这段动画，仍由详情面板的滑入负责；
 * 系统「减少动态效果」或「正文推入方向 = 无」时直接瞬时替换。
 */
export function MobileEntryContentSwitch({
  entryId,
  children,
}: MobileEntryContentSwitchProps) {
  const reduceMotion = useUISettingKey("reduceMotion");
  const pushDirection = useUISettingKey("articlePushDirection");
  const direction = useMobileEntrySwitchDirection();
  const noMotion = reduceMotion || pushDirection === "none";

  if (noMotion) {
    return (
      <div
        className="h-full min-h-0 w-full"
        data-mobile-entry-switch="none"
      >
        {children}
      </div>
    );
  }

  return (
    <div
      className="relative h-full min-h-0 w-full overflow-hidden"
      data-mobile-entry-switch={direction}
    >
      <AnimatePresence initial={false}>
        <motion.div
          key={entryId}
          className="absolute inset-0"
          data-mobile-entry-switch-slide={entryId}
          variants={SLIDE_VARIANTS}
          initial="enter"
          animate="center"
          exit="exit"
          transition={SWITCH_TRANSITION}
          style={{ willChange: "transform" }}
        >
          {children}
        </motion.div>
      </AnimatePresence>
    </div>
  );
}