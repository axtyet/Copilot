import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import { QueryClientProvider } from "@tanstack/react-query";
import "./index.css";
import "m3-ripple/ripple.css";
import App from "./App.tsx";
import { queryClient } from "@/lib/queryClient";
import { bootstrapQueryCache } from "@/lib/query-persist";
import { I18nProvider } from "@/components/i18n-provider";
import { ErrorBoundary } from "@/components/error-boundary";
import {
  ensureOwnership,
  startOfflineScheduler,
  clearAllForAccount,
} from "@/lib/offline-cache";
import { attachOfflineCacheWatcher, useOfflineCacheStore } from "@/stores/offline-cache-store";
import { useAuthStore, type AuthState } from "@/stores/auth-store";
import { flushPendingOfflineOps, getAuthToken, getEntry, listEntries } from "@/api";
// 宿主效果执行器（结果 kind = hostEffects）的注册点：宿主自己的状态只由宿主自己写
import "@/themes/theme-write-effect";
import "@/screen-effect/screen-write-effect";
import { ScreenEffectLayer } from "@/screen-effect/ScreenEffectLayer";

const BOOT_READY_ATTR = "data-krss-boot-ready";
const BOOT_SOFT_PARAM = "_boot_soft";
const BOOT_HARD_PARAM = "_boot_hard";
const bootStartTime = performance.now();

type NavigatorWithStandalone = Navigator & { standalone?: boolean };

function logBoot(message: string, detail?: unknown): void {
  if (detail === undefined) {
    console.info("[boot]", message);
    return;
  }
  console.info("[boot]", message, detail);
}

function markBootReady(): void {
  window.__KRSS_BOOT_READY__ = true;
  document.documentElement.setAttribute(BOOT_READY_ATTR, "1");

  const url = new URL(window.location.href);
  let changed = false;
  if (url.searchParams.has(BOOT_SOFT_PARAM)) {
    url.searchParams.delete(BOOT_SOFT_PARAM);
    changed = true;
  }
  if (url.searchParams.has(BOOT_HARD_PARAM)) {
    url.searchParams.delete(BOOT_HARD_PARAM);
    changed = true;
  }

  if (changed) {
    history.replaceState(
      history.state,
      "",
      `${url.pathname}${url.search}${url.hash}`,
    );
  }

  logBoot("react mounted", {
    boot_ms: Math.round(performance.now() - bootStartTime),
  });
}

window.addEventListener("error", (event) => {
  console.error("[boot] window error", event.error ?? event.message);
});

window.addEventListener("unhandledrejection", (event) => {
  console.error("[boot] unhandled rejection", event.reason);
});

// BFCache restore: invalidate all queries to ensure fresh data
// when the page is restored from back-forward cache (e.g. Android PWA re-enter)
window.addEventListener("pageshow", (event) => {
  if (!event.persisted) return;

  logBoot("pageshow restored from bfcache, invalidating queries");
  queryClient.invalidateQueries();
});

const isStandalone =
  window.matchMedia("(display-mode: standalone)").matches ||
  (window.navigator as NavigatorWithStandalone).standalone === true;

logBoot("main entry executed", {
  is_standalone: isStandalone,
  visibility_state: document.visibilityState,
});

if ("serviceWorker" in navigator) {
  navigator.serviceWorker
    .getRegistration()
    .then((registration) => {
      if (!registration) {
        logBoot("service worker status", { registered: false });
        return;
      }

      logBoot("service worker status", {
        registered: true,
        has_controller: !!navigator.serviceWorker.controller,
        active_state: registration.active?.state ?? null,
        waiting_state: registration.waiting?.state ?? null,
      });
    })
    .catch((error) => {
      console.error("[boot] failed to read service worker status", error);
    });
}

/**
 * 离线阅读集成（issue #25）：
 * - 订阅写队列变化刷新统计；
 * - 登录后校验账号指纹、回放队列、启动预取 / 定时清理调度；
 * - 登出 / 未授权时清掉本账号离线缓存与队列。
 */
function setupOfflineIntegration(): () => void {
  if (typeof window === "undefined") {
    return () => undefined;
  }
  const unsubscribeWatcher = attachOfflineCacheWatcher();
  let stopScheduler: (() => void) | null = null;

  const handleAuth = (state: AuthState, prev: AuthState): void => {
    if (state === "authenticated") {
      void ensureOwnership(getAuthToken());
      void flushPendingOfflineOps();
      stopScheduler?.();
      stopScheduler = startOfflineScheduler(
        {
          onFlush: () => void flushPendingOfflineOps(),
          onPrefetched: () =>
            void useOfflineCacheStore.getState().refreshStats(),
        },
        { fetchList: listEntries, fetchEntry: getEntry },
      );
    } else if (prev === "authenticated") {
      stopScheduler?.();
      stopScheduler = null;
      void clearAllForAccount();
    }
  };

  const unsubscribeAuth = useAuthStore.subscribe((state, prev) =>
    handleAuth(state.state, prev.state),
  );
  // subscribe 不回放当前值：首屏已登录时补跑一次
  handleAuth(useAuthStore.getState().state, "loading");

  return () => {
    unsubscribeAuth();
    unsubscribeWatcher();
    stopScheduler?.();
  };
}

/**
 * 29：渲染前先把 IndexedDB 里的缓存恢复进 queryClient，让首帧就拿到上次的条目
 * （stale-but-instant），随后组件挂载靠各查询自己的 staleTime 自动后台重拉。
 * `bootstrapQueryCache` 内部带超时兜底，IndexedDB 异常也不会卡住启动；
 * 非浏览器环境（测试）里整体 no-op。
 */
async function renderApp(): Promise<void> {
  await bootstrapQueryCache(queryClient);
  setupOfflineIntegration();

  createRoot(document.getElementById("root")!).render(
    <StrictMode>
      <QueryClientProvider client={queryClient}>
        <I18nProvider>
          {/* 全局错误兜底：任何渲染期未捕获错误都退回可重试的错误页，而不是整页白屏 */}
          <ErrorBoundary context="app">
            <App />
            {/* 整页显示效果层：portal 到 body 平级覆盖（登录态 / 未登录 / 弹窗 / 移动端全覆盖） */}
            <ScreenEffectLayer />
          </ErrorBoundary>
        </I18nProvider>
      </QueryClientProvider>
    </StrictMode>,
  );

  markReadyAfterPaint();
}

/**
 * 22-1：**隐藏页面不跑 rAF**，所以「等两帧」在后台/被遮挡时会永远等不到 ——
 * 而 index.html 的 boot guard 会把「3.5s 还没就绪」当成启动卡死并**自己整页重载**
 * （实测：后台加载 PWA → t+3567ms 软重载 → t+12059ms 再清 SW/缓存重载一次）。
 * 隐藏时没有一帧要等，直接算就绪；可见时照旧等两帧（这是「React 真的画出来了」的判据）。
 */
function markReadyAfterPaint(): void {
  if (document.visibilityState === "hidden") {
    markBootReady();
    return;
  }

  requestAnimationFrame(() => {
    requestAnimationFrame(markBootReady);
  });
}

void renderApp();
