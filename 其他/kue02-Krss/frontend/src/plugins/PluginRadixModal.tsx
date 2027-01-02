import { useEffect, useId, useRef, type ReactNode } from "react";
import { Dialog, DialogContent, DialogTitle } from "@/components/ui/dialog";
import { PluginIcon } from "./icons";
import { resolvePluginIcon } from "./plugin-icon-resolve";
import { listenEscape, registerOpenModal } from "./modal-stack";
import type { ModalSize } from "./areas";

/**
 * K1 · 插件模态框的第二个容器（`ModalSpec.container: "radix"`）。
 *
 * 为什么不用 `PluginModal`（HeroUI）：宿主设置页的弹窗是 Radix `Dialog`，
 * 插件模态框要和它「看起来是同一套」时就得用同一套容器 —— HeroUI `Modal` 自带
 * 右上角 X、几何也不同。这里**复用宿主既有** `@/components/ui/dialog`，不自创样式。
 *
 * 四条容器规则（与 `PluginModal` 同口径，落地方式不同）：
 *   1. **没有 X** —— 只留内容 + 页脚，关闭入口由贡献自己给（`DataSource.footer.close`）。
 *   2. **点 / 触遮罩不关** —— `onInteractOutside` + `onFocusOutside` 一律 `preventDefault()`
 *      （iOS Safari 收键盘时 Radix 会把焦点变化判成「点到外面」直接关窗）。
 *   3. **触屏不自动聚焦** —— `(hover: none)` 时 `onOpenAutoFocus` 拦掉，免得软键盘顶飞弹窗。
 *   4. **Esc 只关最上层** —— Radix 自己的 Esc 关闭被 `onEscapeKeyDown` 拦掉，
 *      统一交给 `./modal-stack`（window 捕获阶段，只有最上层、且上面没有别的浮层才响应）。
 */

/** 容器宽度：只有 `lg`（640px）有金标准实测值；`sm` / `md` 是宿主取值。 */
const RADIX_WIDTHS: Record<ModalSize, string> = {
  sm: "w-[420px]",
  md: "w-[540px]",
  lg: "w-[640px]",
};

export interface PluginRadixModalProps {
  isOpen: boolean;
  onClose: () => void;
  title: string;
  description?: string;
  icon?: string;
  /** 所属插件 id；包内资产图标必需，缺省读上下文 */
  pluginId?: string;
  size?: ModalSize;
  children: ReactNode;
  /** 页脚内容（宿主包一层「备注 + 关闭」的边框条） */
  footer?: ReactNode;
  /** 给测试 / 宿主识别用 */
  "data-testid"?: string;
}

export function PluginRadixModal({
  isOpen,
  onClose,
  title,
  description,
  icon,
  pluginId,
  size = "md",
  children,
  footer,
  "data-testid": testId,
}: PluginRadixModalProps) {
  const dialogId = useId();
  const onCloseRef = useRef(onClose);

  useEffect(() => {
    onCloseRef.current = onClose;
  }, [onClose]);

  // 规则 4：Esc 交给插件模态框栈（只有最上层响应）。依赖里不带 onClose —— 重新登记会把栈顺序弄乱。
  useEffect(() => {
    if (!isOpen) return;
    const unregister = registerOpenModal(dialogId);
    const stopListening = listenEscape(dialogId, () => onCloseRef.current());
    return () => {
      unregister();
      stopListening();
    };
  }, [isOpen, dialogId]);

  const hasIcon = resolvePluginIcon(icon, pluginId).kind !== "none";

  return (
    <Dialog
      open={isOpen}
      onOpenChange={(open) => {
        if (!open) onClose();
      }}
    >
      <DialogContent
        className={`flex max-h-[85vh] ${RADIX_WIDTHS[size]} max-w-[92vw] flex-col gap-0 overflow-hidden p-0 max-sm:top-auto max-sm:bottom-0 max-sm:left-0 max-sm:max-h-[85dvh] max-sm:w-full max-sm:max-w-none max-sm:translate-x-0 max-sm:translate-y-0 max-sm:rounded-b-none`}
        data-plugin-modal-dialog={dialogId}
        data-testid={testId}
        // 规则 2：点 / 触遮罩不关（只留贡献自己给的关闭入口）
        onInteractOutside={(event) => event.preventDefault()}
        onFocusOutside={(event) => event.preventDefault()}
        // 规则 4：Radix 自己的 Esc 关闭关掉，交给 modal-stack
        onEscapeKeyDown={(event) => event.preventDefault()}
        // 规则 3：触屏不自动聚焦
        onOpenAutoFocus={(event) => {
          // 老环境 / jsdom 没有 matchMedia：按桌面处理（照常自动聚焦），不崩
          if (
            typeof window !== "undefined" &&
            typeof window.matchMedia === "function" &&
            window.matchMedia("(hover: none)").matches
          ) {
            event.preventDefault();
          }
        }}
      >
        <div className="flex shrink-0 items-start gap-3 border-b border-border/50 px-5 py-4">
          {hasIcon && (
            <span className="flex size-10 shrink-0 items-center justify-center rounded-xl bg-primary/10 text-primary">
              <PluginIcon name={icon} pluginId={pluginId} className="size-5" strokeWidth={1.75} />
            </span>
          )}
          <div className="min-w-0 flex-1">
            <DialogTitle className="text-base font-semibold">{title}</DialogTitle>
            {description && (
              <p className="mt-1 text-xs leading-relaxed text-muted-foreground">{description}</p>
            )}
          </div>
        </div>
        {children}
        {footer && (
          <div className="flex shrink-0 items-center justify-between gap-2 border-t border-border/50 px-5 py-3">
            {footer}
          </div>
        )}
      </DialogContent>
    </Dialog>
  );
}
