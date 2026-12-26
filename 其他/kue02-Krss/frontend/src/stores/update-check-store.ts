import { create } from "zustand";
import { ApiError, checkForUpdate } from "@/api";
import { LS_KEYS, readLocalValue, writeLocalValue } from "@/lib/settings-storage";
import type { UpdateCheckResult } from "@/types/settings";

/**
 * 检查失败的三类原因分开说：限流要「等会儿再试」、仓库配错要「去看配置」，
 * 都塌缩成「连不上 GitHub」只会让用户一直点重试（而每次重试都真打一次 GitHub）。
 */
export type UpdateErrorKind = "rateLimited" | "notFound" | "generic";

export type UpdateCheckStatus = "idle" | "checking" | "success" | "error";

/**
 * 只按状态码分类，不匹配错误文案：文案一改前端会静默退回通用提示，两边都不报错。
 * 429 = 限流（backend/internal/handler/response.go 的 ErrUpdateRateLimited），
 * 404 = 仓库或 Release 不存在（ErrUpdateReleaseNotFound）。
 */
function classifyError(error: unknown): UpdateErrorKind {
  if (error instanceof ApiError) {
    if (error.status === 429) return "rateLimited";
    if (error.status === 404) return "notFound";
  }
  return "generic";
}

/**
 * 自动检查的最小间隔。后端有 10 分钟缓存，这里再挡一层是给「用户反复切页面」用的：
 * 每次切到主页都打一次接口没必要，结果也不会变。
 */
const MIN_INTERVAL_MS = 30 * 60 * 1000;

/** 设备级偏好的本地存储键（不跟账号同步，理由见下面 initialState 的注释）。 */
const AUTO_CHECK_KEY = LS_KEYS.autoCheckUpdate;
const IGNORED_VERSION_KEY = LS_KEYS.ignoredUpdateVersion;

/** 自动检查默认开；只有明确写过 "0" 才关，脏值一律按默认。 */
function readAutoCheck(): boolean {
  return readLocalValue(AUTO_CHECK_KEY) !== "0";
}

/** 记住的「已忽略本次更新」版本号；空串/空白视为没忽略。 */
function readIgnoredVersion(): string | null {
  const raw = readLocalValue(IGNORED_VERSION_KEY)?.trim();
  return raw ? raw : null;
}

interface UpdateCheckState {
  status: UpdateCheckStatus;
  result: UpdateCheckResult | null;
  errorKind: UpdateErrorKind;
  errorMessage: string | null;
  /** 429 限流时 GitHub 给出的配额重置时间（RFC3339），用于提示「预计何时恢复」；其他情况为 null */
  rateLimitResetAt: string | null;
  /** 上次成功检查的时刻（毫秒），null = 还没成功过 */
  checkedAt: number | null;
  /**
   * 上次发起检查的时刻（毫秒），不论成败。节流看它而不是 checkedAt：
   * 限流期间若只按成功时间节流，每次打开关于页都会再打一次 GitHub，
   * 只会让限流更久。
   */
  lastAttemptAt: number | null;
  /**
   * 更新详情弹窗的开关。放在 store 里是因为有两个入口：关于页的横幅按钮、
   * 右下角提示上的「查看更新内容」——两个入口都只打开这个弹窗，不进设置页。
   */
  detailOpen: boolean;
  /**
   * 右下角提示当前是否挂在屏幕上。PWA 刷新提示靠它避让 —— 用 `result.hasUpdate`
   * 判断的话，用户把提示关掉之后它仍会一直停在上面一层，底下空出一块。
   */
  toastVisible: boolean;
  /**
   * 用户点「忽略本次更新」记住的版本号（持久化到本地）。下次发版（版本号变了）
   * 会重新提示；同一个版本不再自动弹提示 / 弹关于页横幅。
   */
  ignoredVersion: string | null;
  /**
   * 是否自动检查更新（持久化到本地）。设备级偏好：每台设备自己决定要不要自动查，
   * 所以不走服务端账号同步 —— 一台关掉不该让另一台也不再检查。
   * 手动点「检查更新」不受此开关影响。
   */
  autoCheckUpdate: boolean;

  /**
   * 检查一次。
   * - `force: false`（默认）：30 分钟内检查过就跳过，用于进主页/进关于页的自动检查。
   * - `force: true`：跳过节流，用于用户点「检查更新」。
   * 并发调用共享同一次请求（inFlight 去重），不会打穿 GitHub 的匿名配额。
   */
  check: (options?: { force?: boolean }) => Promise<void>;
  /** 打开/关闭更新详情弹窗（关于页与右下角提示共用）。 */
  setDetailOpen: (open: boolean) => void;
  /** 忽略某个版本（不再自动提示这一版）；持久化。 */
  ignoreVersion: (version: string) => void;
  /** 切换「自动检查更新」；持久化。 */
  setAutoCheckUpdate: (enabled: boolean) => void;
  /**
   * 已经提示过（或用户已关掉）的版本号。右下角提示靠它去重：
   * 没有它，用户每次点关闭、每次重渲染都会再弹一次。
   */
  announcedVersion: string | null;
  markAnnounced: (version: string) => void;
  /** 右下角提示的显示状态，由 `components/update-checker.tsx` 维护。 */
  setToastVisible: (visible: boolean) => void;
  /** 只给测试与登出用：把 store 恢复到初始态，避免跨用例/跨账号互相污染。 */
  reset: () => void;
}

const initialState = {
  status: "idle" as UpdateCheckStatus,
  result: null,
  errorKind: "generic" as UpdateErrorKind,
  errorMessage: null,
  rateLimitResetAt: null,
  checkedAt: null,
  lastAttemptAt: null,
  detailOpen: false,
  toastVisible: false,
  announcedVersion: null,
} as const;

/** 进行中的请求；模块级而不是 state，免得它变化触发重渲染 */
let inFlight: Promise<void> | null = null;

/**
 * 代际号。`reset()`（登出）会让在飞的请求作废：它回来时既不能写结果，
 * 也不能把新请求的 `inFlight` 清掉 —— 否则旧账号的结果会落到新账号身上，
 * 去重标记也会被提前释放。
 */
let generation = 0;

export const useUpdateCheckStore = create<UpdateCheckState>((set, get) => ({
  ...initialState,
  // 设备级偏好：从本地读一次即可，登录/登出不清（不是账号数据）。
  autoCheckUpdate: readAutoCheck(),
  ignoredVersion: readIgnoredVersion(),

  check: async (options = {}) => {
    if (inFlight) {
      // 非强制调用直接复用进行中的请求；强制调用（切通道 / 更新完成后的刷新）
      // 不能复用切换前发起的那次检查，否则会把旧通道的结果再写回来。
      if (!options.force) return inFlight;
      await inFlight;
      if (inFlight) return inFlight;
    }

    const { lastAttemptAt } = get();
    const throttled =
      lastAttemptAt !== null && Date.now() - lastAttemptAt < MIN_INTERVAL_MS;
    if (!options.force && throttled) return;

    set({
      status: "checking",
      errorMessage: null,
      rateLimitResetAt: null,
      lastAttemptAt: Date.now(),
    });

    inFlight = (async () => {
      const myGeneration = generation;
      try {
        const result = await checkForUpdate();
        if (myGeneration !== generation) return;
        set({
          status: "success",
          result,
          errorMessage: null,
          rateLimitResetAt: null,
          checkedAt: Date.now(),
        });
      } catch (error) {
        if (myGeneration !== generation) return;
        set({
          status: "error",
          errorKind: classifyError(error),
          errorMessage: error instanceof Error ? error.message : String(error),
          rateLimitResetAt: error instanceof ApiError ? error.resetAt : null,
        });
      } finally {
        if (myGeneration === generation) inFlight = null;
      }
    })();

    return inFlight;
  },

  setDetailOpen: (open) => set({ detailOpen: open }),

  ignoreVersion: (version) => {
    const v = version.trim();
    if (!v) return;
    writeLocalValue(IGNORED_VERSION_KEY, v);
    set({ ignoredVersion: v });
  },

  setAutoCheckUpdate: (enabled) => {
    writeLocalValue(AUTO_CHECK_KEY, enabled ? "1" : "0");
    set({ autoCheckUpdate: enabled });
  },

  markAnnounced: (version) => set({ announcedVersion: version }),

  setToastVisible: (visible) => set({ toastVisible: visible }),

  reset: () => {
    generation += 1;
    inFlight = null;
    // 设备级偏好（忽略的版本 / 自动检查开关）不属于账号数据，登出后仍保留。
    set({
      ...initialState,
      autoCheckUpdate: readAutoCheck(),
      ignoredVersion: readIgnoredVersion(),
    });
  },
}));
