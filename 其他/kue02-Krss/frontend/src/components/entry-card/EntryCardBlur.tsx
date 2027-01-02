import type { ReactNode } from "react";
import { cn } from "@/lib/utils";
import { useEntryCardDecoration } from "@/plugins/entry-card-decorations";

interface EntryCardBlurProps {
  /** 条目 id；缺省（如订阅预览不在库内）视为无装饰，原样渲染。 */
  entryId?: string;
  children: ReactNode;
  /** 外层追加类名（圆角、布局类等）；模糊态外层为 `relative overflow-hidden`。 */
  className?: string;
  /** 内层模糊层撑满父容器（整块 canvas / 满高卡片用）。 */
  fill?: boolean;
}

/**
 * 通用条目卡片装饰容器（对应宿主能力 `entry.card.decorate`）。
 *
 * 装饰由插件决定，宿主只负责把 `blur` 整卡渲染出来：
 * - `clear`：无装饰，原样渲染 children（零包裹、零副作用）。
 * - `unknown`：装饰还没取回，内容 `opacity-0` 保持占位，避免普通卡片先闪一下清晰内容。
 * - `blur`：整张卡片的所有视觉内容（标题、来源、头像、摘要、缩略图、操作区）作为
 *   **一个整体** 包裹模糊：内层 `aria-hidden inert` + `pointer-events-none select-none`，
 *   整块 `blur(10px) saturate(0.85) brightness(1.02)` + 轻微 `scale(1.03)` 防边缘露底；
 *   最上层叠一块与设置页卡片同风格的发丝线磨砂表面（pointer-events-none，点击穿透到
 *   卡片外壳自己的 onClick / 链接，仍可打开详情 / 灯箱）。
 *
 * 约定：一张卡只包这一层；不要分别包缩略图、标题、正文各一块。
 */
export function EntryCardBlur({
  entryId,
  children,
  className,
  fill = false,
}: EntryCardBlurProps) {
  const decor = useEntryCardDecoration(entryId);

  if (decor === "clear") return <>{children}</>;

  if (decor === "unknown") {
    // 状态未取回：视觉上透明占位，同时禁止交互与读屏，避免清晰内容提前被点击/朗读
    return (
      <div
        className={cn("pointer-events-none select-none", fill && "h-full w-full", className)}
        style={{ opacity: 0 }}
        aria-hidden
        inert
      >
        {children}
      </div>
    );
  }

  return (
    <div
      className={cn(
        "relative overflow-hidden rounded-2xl border border-border/60 bg-card/30 shadow-nf-sm",
        className,
      )}
      data-entry-card-blur=""
    >
      <div
        aria-hidden
        inert
        className={cn("pointer-events-none select-none", fill && "h-full w-full")}
        style={{
          filter: "blur(10px) saturate(0.85) brightness(1.02)",
          transform: "scale(1.03)",
          transformOrigin: "center",
        }}
      >
        {children}
      </div>
      {/* 磨砂表皮：对齐设置 SectionCard 的发丝线 / 半透明白底 / 轻阴影，不再压成一块灰方块 */}
      <div
        aria-hidden
        className="pointer-events-none absolute inset-0 rounded-2xl bg-card/20 backdrop-blur-sm"
      />
    </div>
  );
}
