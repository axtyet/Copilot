import { Component, useState, type ErrorInfo, type ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";
import { Check, Copy, RefreshCw, RotateCcw, TriangleAlert } from "lucide-react";

/**
 * 全局 / 单条错误兜底。
 *
 * 背景：本项目此前**没有任何全局 ErrorBoundary**。React 里只要某个组件在渲染期抛出未捕获错误，
 * 整个应用树会被卸载 —— 表现就是「整页纯白、只能刷新 / 重开 App」。社媒视图下滑时的白屏
 * （用户 2026-11-30 报，WebKit 真机必现、桌面偶发）正是这种形态：某一条内容渲染出错拖垮了整页。
 *
 * 这里加两层兜底：
 * 1) main.tsx 包住整个 App 的全局兜底 —— 出错时显示「页面出了点问题」+ 错误详情 + 重试/重新加载，
 *    而不是白屏；
 * 2) 列表逐条兜底 —— 单条卡片崩了只跳过那一张并显示占位，剩下的内容照常显示、照常能滑。
 *
 * 错误同时会写入 `window.__krssErrors`（供定位），并 `console.error` 打出组件栈。
 */

export interface AppErrorRecord {
  at: number;
  source: "boundary" | "window" | "rejection";
  message: string;
  stack?: string;
  context?: string;
}

type WindowWithErrors = Window & { __krssErrors?: AppErrorRecord[] };

/** 把一条错误记进内存环形缓冲（最多 50 条），方便在控制台 / 兜底面板里排查。 */
export function recordAppError(
  record: Omit<AppErrorRecord, "at">,
): void {
  try {
    const win = window as WindowWithErrors;
    const list = win.__krssErrors ?? (win.__krssErrors = []);
    list.push({ ...record, at: Date.now() });
    if (list.length > 50) list.splice(0, list.length - 50);
  } catch {
    // 记录失败本身绝不能影响兜底渲染
  }
}

function formatErrorDetail(error: Error): string {
  const message = error.message || String(error);
  const stack = error.stack;
  if (!stack) return message;
  // 只保留到第一条调用栈分组，太长在面板里也没法看
  return `${message}\n${stack.split("\n").slice(0, 8).join("\n")}`;
}

interface ErrorBoundaryProps {
  children: ReactNode;
  /** 自定义兜底；不传则用整页 AppErrorFallback */
  fallback?: (error: Error, reset: () => void) => ReactNode;
  /** 变化时自动清错重试（例如切换到另一条）。必须是稳定值，勿每次 render 新建对象。 */
  resetKey?: string | number;
  /** 记录上下文，便于定位是哪一条 */
  context?: string;
  onError?: (error: Error, info: ErrorInfo) => void;
}

interface ErrorBoundaryState {
  error: Error | null;
}

export class ErrorBoundary extends Component<
  ErrorBoundaryProps,
  ErrorBoundaryState
> {
  state: ErrorBoundaryState = { error: null };

  static getDerivedStateFromError(error: Error): ErrorBoundaryState {
    return { error };
  }

  componentDidCatch(error: Error, info: ErrorInfo): void {
    recordAppError({
      source: "boundary",
      message: error.message || String(error),
      stack: error.stack,
      context: this.props.context,
    });
    console.error(
      "[ErrorBoundary]",
      this.props.context ?? "",
      error,
      info.componentStack,
    );
    this.props.onError?.(error, info);
  }

  componentDidUpdate(prevProps: ErrorBoundaryProps): void {
    if (this.state.error && prevProps.resetKey !== this.props.resetKey) {
      this.reset();
    }
  }

  reset = (): void => {
    this.setState({ error: null });
  };

  render(): ReactNode {
    const { error } = this.state;
    if (error) {
      if (this.props.fallback) return this.props.fallback(error, this.reset);
      return <AppErrorFallback error={error} reset={this.reset} />;
    }
    return this.props.children;
  }
}

/** 整页兜底：把「白屏」变成「可读的错误 + 重试 / 重新加载 + 可复制详情」。 */
export function AppErrorFallback({
  error,
  reset,
}: {
  error: Error;
  reset: () => void;
}) {
  const { t } = useTranslation();
  const [copied, setCopied] = useState(false);
  const detail = formatErrorDetail(error);

  const handleCopy = async (): Promise<void> => {
    try {
      await navigator.clipboard.writeText(detail);
      setCopied(true);
      window.setTimeout(() => setCopied(false), 1500);
    } catch {
      // 剪贴板不可用（非 https / 无权限）：忽略，用户仍可手动选中上面的文字
    }
  };

  return (
    <div
      role="alert"
      aria-live="assertive"
      className="flex min-h-[var(--app-dvh)] w-full items-center justify-center bg-background p-6 text-foreground"
    >
      <div className="w-full max-w-md rounded-2xl border border-border bg-card p-6 shadow-nf-md">
        <div className="flex items-start gap-3">
          <span className="flex size-10 shrink-0 items-center justify-center rounded-full bg-destructive/10 text-destructive">
            <TriangleAlert className="size-5" />
          </span>
          <div className="min-w-0">
            <h1 className="text-base font-semibold">
              {t("error_boundary.title")}
            </h1>
            <p className="mt-1 text-sm leading-relaxed text-muted-foreground">
              {t("error_boundary.description")}
            </p>
          </div>
        </div>

        <pre className="mt-4 max-h-40 overflow-auto rounded-lg border border-border bg-default p-3 text-xs leading-relaxed whitespace-pre-wrap break-words text-muted-foreground">
          {detail}
        </pre>

        <div className="mt-5 flex flex-wrap items-center gap-2">
          <Button
            size="sm"
            variant="primary"
            className="gap-1.5"
            onPress={reset}
          >
            <RotateCcw className="size-4" />
            {t("error_boundary.retry")}
          </Button>
          <Button
            size="sm"
            variant="ghost"
            className="gap-1.5"
            onPress={() => window.location.reload()}
          >
            <RefreshCw className="size-4" />
            {t("error_boundary.reload")}
          </Button>
          <Button
            size="sm"
            variant="ghost"
            className="gap-1.5 text-muted-foreground"
            onPress={handleCopy}
          >
            {copied ? <Check className="size-4" /> : <Copy className="size-4" />}
            {copied ? t("error_boundary.copied") : t("error_boundary.copy")}
          </Button>
        </div>
      </div>
    </div>
  );
}

/** 单条兜底：一张卡片崩了只把这行换成占位，不拖垮整页。 */
export function EntryRowErrorFallback({
  error,
  onRetry,
}: {
  error: Error;
  onRetry: () => void;
}) {
  const { t } = useTranslation();
  return (
    <div
      role="alert"
      className="mx-auto my-2 w-full max-w-[clamp(45ch,60vw,65ch)] rounded-xl border border-border bg-card px-4 py-3"
    >
      <div className="flex items-center gap-2">
        <TriangleAlert className="size-4 shrink-0 text-destructive" />
        <span className="min-w-0 flex-1 text-sm text-muted-foreground">
          {t("error_boundary.row_failed")}
        </span>
        <Button
          size="sm"
          variant="ghost"
          className="shrink-0 gap-1 text-xs"
          onPress={onRetry}
        >
          <RotateCcw className="size-3.5" />
          {t("error_boundary.retry")}
        </Button>
      </div>
      <p
        className="mt-1 truncate text-xs text-muted-foreground/70"
        title={error.message}
      >
        {error.message}
      </p>
    </div>
  );
}
