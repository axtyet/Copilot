import type { ReactNode } from "react";
import { cn } from "@/lib/utils";

interface R18BlurProps {
  /** 是否模糊：false 时原样渲染 children（零包裹、零副作用） */
  active: boolean;
  children: ReactNode;
  /** 追加在最外层包裹上的类名（用于承接原来的布局类） */
  className?: string;
  /**
   * 让内层模糊层撑满高度（照片墙那种整块 canvas / 满高容器需要）。
   * 普通卡片不需要，保持 `false` 让内层高度由内容决定。
   */
  fill?: boolean;
}

/**
 * R18 内容模糊原语：把「会被看到的视觉内容」整块模糊，并压一层主题色薄纱，
 * 让文字与图片既不可读，也不易辨认轮廓；不挂任何文字标识。
 *
 * 关键约定：
 * - `active === false` 时直接 `<>{children}</>`，不插任何 DOM，保证与原来完全一致。
 * - `active === true` 时外层 `relative overflow-hidden` 包裹，内层子节点模糊
 *   （`blur(20px) saturate(0.72)` + `scale(1.12)` 盖住边缘），并 `pointer-events-none` +
 *   `aria-hidden` + `inert`；薄纱层同样 `pointer-events-none` —— 点击会穿透到卡片外壳
 *   自己的 onClick（点开详情/灯箱）。
 * - 只包裹「视觉内容」，不要把整张卡（含 onClick 的外壳）塞进来，否则点击会被
 *   `pointer-events-none` 吞掉。
 */
export function R18Blur({ active, children, className, fill = false }: R18BlurProps) {
  if (!active) return <>{children}</>;

  return (
    <div className={cn("relative overflow-hidden", className)}>
      <div
        aria-hidden
        inert
        className={cn("pointer-events-none select-none", fill && "h-full w-full")}
        style={{
          filter: "blur(20px) saturate(0.72) brightness(0.98)",
          transform: "scale(1.12)",
          transformOrigin: "center",
        }}
      >
        {children}
      </div>
      {/* 主题色薄纱：叠在模糊层上，进一步压掉形状与色块 */}
      <div
        aria-hidden
        className="pointer-events-none absolute inset-0 bg-background/12"
      />
    </div>
  );
}
