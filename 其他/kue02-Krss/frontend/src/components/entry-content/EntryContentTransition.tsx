import type { ReactNode } from "react";
import { AnimatePresence, motion } from "framer-motion";
import { useUISettingKey } from "@/hooks/useUISettings";
import {
  INNER_PUSH_ANIMATE,
  PUSH_TRANSITION,
  innerPushExitFor,
  innerPushInitialFor,
  pushAnimateFor,
  pushExitFor,
  pushInitialFor,
  pushPaneKey,
} from "./reader-transition";

interface EntryContentTransitionProps {
  /** 当前选中的条目 id（null = 还没选过任何条目） */
  entryId: string | null;
  children: ReactNode;
}

/**
 * 桌面三栏 · 第三栏（正文区）的转场。
 *
 * 两层嵌套，分工明确：
 * - **外层**（首次推进 / 关闭退出）：`key={pushPaneKey(entryId)}` —— 只在 null ↔ 有值时切换，
 *   负责「第一次选中」整块按方向推入、以及关闭时按方向滑出。必须 `mode="wait"`（见下）。
 * - **内层**（每次换文章）：`key={entryId}` + `mode="popLayout"` —— 每次切换 id 都把新旧两块
 *   同时一进一出（right: `x 100%→0` / `-100%`；bottom: `y 100%→0` / `-100%`，100% 是 pane 相对，
 *   不是 100vw），因此**每次切换都整块推入**，而不是旧版只做上下 50px 滑动。
 *
 * 「无」档（`articlePushDirection === "none"`）与 `reduceMotion` 时两层都不位移、duration 0，
 * 选中即瞬时显示 / 切换。
 *
 * 为什么外层坚持 `mode="wait"` 而不是 popLayout：第三栏是正常文档流，且「悬停大图」档下
 * 还伴随整列由 0 宽展开（ThreeColumnLayout 的 hideContent）—— 宽度与转场同时变化会让
 * popLayout 的脱流测量失效，两个 pane 一起占流、各被压成一半（实测 h 473,473 对 945）。
 * 内层处在一个固定尺寸的内容 pane 内、宽度稳定，popLayout 安全。
 */
export function EntryContentTransition({
  entryId,
  children,
}: EntryContentTransitionProps) {
  const reduceMotion = useUISettingKey("reduceMotion");
  /* 实验布局批：正文推入方向（right 从右 / bottom 从下 / none 无动画）；down 走内联合列 */
  const pushDirection = useUISettingKey("articlePushDirection");
  const noMotion = reduceMotion || pushDirection === "none";

  const innerInitial = (): Record<string, string | number> =>
    noMotion ? {} : { ...innerPushInitialFor(pushDirection) };
  const innerExit = (): Record<string, string | number> =>
    noMotion ? {} : { ...innerPushExitFor(pushDirection) };

  return (
    <AnimatePresence initial={false} mode="wait">
      <motion.div
        key={pushPaneKey(entryId)}
        /* relative：内层 popLayout 把退场块脱流成 absolute，需锚在这个固定尺寸 pane 内 */
        className="relative h-full min-h-0 w-full"
        data-transition-pane={pushPaneKey(entryId)}
        initial={noMotion ? {} : pushInitialFor(pushDirection)}
        animate={pushAnimateFor(pushDirection)}
        exit={
          entryId
            ? noMotion
              ? { transition: { duration: 0 } }
              : {
                  ...pushExitFor(pushDirection),
                  transition: { ...PUSH_TRANSITION },
                }
            : /* 空态（占位）退场不占观感：它在收起态本来就被收成 0 宽、看不见，
                 瞬时退掉即可，免得 wait 下推进前先干等半秒。
                 必须显式 type:"tween" —— spring 会忽略 duration，实测会拖到 945ms。 */
              { opacity: 0, transition: { duration: 0, type: "tween" } }
        }
        transition={noMotion ? { duration: 0 } : { ...PUSH_TRANSITION }}
        style={{ willChange: "transform" }}
      >
        <AnimatePresence mode="popLayout" initial={false}>
          <motion.div
            key={entryId ?? "empty"}
            className="h-full min-h-0 w-full"
            data-transition-slide={entryId ?? "empty"}
            initial={innerInitial()}
            animate={{
              ...INNER_PUSH_ANIMATE,
              transition: { ...PUSH_TRANSITION },
            }}
            exit={
              noMotion
                ? {}
                : { ...innerExit(), transition: { ...PUSH_TRANSITION } }
            }
            transition={noMotion ? { duration: 0 } : { ...PUSH_TRANSITION }}
          >
            {children}
          </motion.div>
        </AnimatePresence>
      </motion.div>
    </AnimatePresence>
  );
}
