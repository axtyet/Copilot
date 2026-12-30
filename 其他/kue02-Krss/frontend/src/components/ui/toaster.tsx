import { useEffect, useRef } from "react";
import { createPortal } from "react-dom";
import { TriangleAlert } from "lucide-react";
import { dismissToast, useToasts } from "@/stores/toast-store";

/** 全局提示条：底部居中，自动消失（配合 stores/toast-store 使用） */
export function Toaster() {
  const toasts = useToasts();
  const hasToasts = toasts.length > 0;
  const containerRef = useRef<HTMLDivElement | null>(null);

  // React Aria 的 Modal 会把 body 下所有非弹窗节点（包括本浮层）标成 inert，
  // 弹窗里触发的同步完成提示因此既看得到也点不了，这里在挂载/被重新标 inert 时清掉。
  useEffect(() => {
    const node = containerRef.current;
    if (!node) return;
    const clearInert = () => {
      if (node.hasAttribute("inert")) node.removeAttribute("inert");
    };
    clearInert();
    const observer = new MutationObserver(clearInert);
    observer.observe(node, { attributes: true, attributeFilter: ["inert"] });
    return () => observer.disconnect();
  }, [hasToasts]);

  if (!hasToasts) return null;

  // HeroUI Modal/Drawer/Select 的 overlay 层是 100000（toast 旧值 z-[60] 会被弹窗遮住），
  // 同步完成、添加来源这类提示常发生在弹窗里，必须挂到 body 并压在所有浮层最上面。
  return createPortal(
    <div
      ref={containerRef}
      className="pointer-events-none fixed inset-x-0 bottom-20 z-[100010] flex flex-col items-center gap-2"
    >
      {toasts.map((toast) => (
        <button
          key={toast.id}
          type="button"
          onClick={() => {
            // 58-3：带动作的 Toast（如「新增 N 条」）点了先执行动作再关掉；
            // 普通 Toast 仍然只是「点一下立即关闭」。
            toast.onClick?.();
            dismissToast(toast.id);
          }}
          className="nf-enter pointer-events-auto inline-flex max-w-[80vw] items-center gap-1.5 rounded-full border border-border/60 bg-overlay/90 px-3.5 py-1.5 text-xs font-medium text-foreground shadow-nf backdrop-blur-xl transition-colors duration-200 hover:bg-overlay"
        >
          {toast.tone === "danger" && (
            <TriangleAlert
              className="size-3.5 shrink-0 text-destructive"
              aria-hidden="true"
            />
          )}
          <span className="min-w-0 truncate">{toast.message}</span>
        </button>
      ))}
    </div>,
    document.body,
  );
}
