/**
 * `/api/proxy/image` 代理图片并发调度器。
 *
 * 背景：浏览器对同源（127.0.0.1:15420 HTTP/1.1）只有 6 个并发连接。列表里挂起的
 * 代理图片占满连接后，`/api/entries` 与页面导航的 TTFB 被拖到 9s+；旧标签页挂起的
 * 图片也会影响同 profile 的其它 Krss 标签。只加 `fetchPriority` 并不能保证不占满连接，
 * 因此这里用一个有并发上限的池子统一收口 Web / App 两条链路的代理图片请求。
 *
 * 调度纪律：
 *  1. **并发上限**：默认 2 个在跑（常量可注入测试），给 `/api/entries` 等 API 留
 *     下 3–4 个浏览器连接；
 *  2. **两级优先级**：`high`（正在渲染的图片）优先于 `low`（`warmEntryImages`
 *     正文预热）。低优先级不得绕过同一并发池，高优先级先把空槽占满后才轮到低优先级；
 *  3. **去重**：同一 URL 的在途请求合并；成功 URL 进有界 LRU 集合，命中不再排队；
 *  4. **可取消**：排队中的任务直接移除；在跑的任务通过 AbortController 让出槽位。
 *     失败不重试、不无限挂起；
 *  5. **非代理 URL 不进池**：`data:` / `blob:` / 普通图标地址原样放行，行为不变。
 *
 * 传输方式可插拔：缺省用浏览器 `new Image()` 同源预载（沿用 cookie / 查询串鉴权）；
 * App 模式由 `use-authed-image` 注入带 token 的 fetch→blob loader，纳入同一信号量。
 */

export type ProxyImagePriority = "high" | "low";

/** 默认并发：留 3–4 个连接给条目列表等 API 请求 */
export const DEFAULT_PROXY_IMAGE_CONCURRENCY = 2;

/** 成功 URL 的有界 LRU 容量，防内存泄漏 */
const LOADED_LIMIT = 128;

/** 真正发请求的方式：resolve(true) = 取到了，resolve(false) = 失败 / 被取消 */
export type ProxyImageLoader = (
  url: string,
  signal: AbortSignal,
) => Promise<boolean>;

export interface ProxyImageScheduleOptions {
  /** 渲染中的图片 high；正文预热 low。缺省 high */
  priority?: ProxyImagePriority;
  /** 可选取消信号：排队中移除，在跑中 abort */
  signal?: AbortSignal;
  /** 自定义取图 loader；缺省用浏览器 `new Image()` 同源预载 */
  load?: ProxyImageLoader;
}

interface QueuedJob {
  url: string;
  priority: ProxyImagePriority;
  load?: ProxyImageLoader;
  signal?: AbortSignal;
  resolve: (result: string | null) => void;
  /** 绑定到外部 signal 的监听，清理时要摘除 */
  abortListener?: () => void;
}

/** 判断是否为走后端图片代理的地址（含同源相对路径与 App 绝对路径） */
export function isProxyImageUrl(src: string | undefined): src is string {
  if (!src) return false;
  if (/^(data:|blob:|javascript:)/i.test(src)) return false;
  return src.includes("/api/proxy/image/");
}

let concurrency = DEFAULT_PROXY_IMAGE_CONCURRENCY;

/** 调整并发上限（测试注入；运行中改动会立刻补空槽） */
export function setProxyImageConcurrency(value: number): void {
  concurrency = Math.max(1, Math.round(value));
  pump();
}

let highQueue: QueuedJob[] = [];
let lowQueue: QueuedJob[] = [];
/** 在途 Promise 按 URL 合并：同一 URL 多个调用方共享一次请求 */
const inflight = new Map<string, Promise<string | null>>();
/** 成功 URL 的有界 LRU（Map 插入序即最近使用序） */
const loaded = new Set<string>();
/** 在跑任务数 */
let active = 0;
/** 在跑任务的 AbortController，取消时按 URL 取出来 abort */
const activeControllers = new Map<string, AbortController>();

/** 缺省 loader：浏览器 `new Image()`，走浏览器自己的图片加载路径，填浏览器缓存 */
function loadWithBrowserImage(
  url: string,
  signal: AbortSignal,
  priority: ProxyImagePriority,
): Promise<boolean> {
  return new Promise((resolve) => {
    if (typeof Image === "undefined") {
      resolve(false);
      return;
    }
    let settled = false;
    const img = new Image();
    img.decoding = "async";
    // 低优先级预热别与正在渲染的内容抢
    img.fetchPriority = priority === "low" ? "low" : "auto";

    const finish = (ok: boolean): void => {
      if (settled) return;
      settled = true;
      signal.removeEventListener("abort", onAbort);
      resolve(ok);
    };
    const onAbort = (): void => {
      img.removeAttribute("src");
      finish(false);
    };

    if (signal.aborted) {
      onAbort();
      return;
    }
    signal.addEventListener("abort", onAbort, { once: true });
    img.onload = () => finish(true);
    img.onerror = () => finish(false);
    img.src = url;
  });
}

function queueFor(priority: ProxyImagePriority): QueuedJob[] {
  return priority === "high" ? highQueue : lowQueue;
}

function takeNext(): QueuedJob | undefined {
  // 高优先级队列先清空，再轮到低优先级
  return highQueue.shift() ?? lowQueue.shift();
}

function addLoaded(url: string): void {
  loaded.delete(url);
  loaded.add(url);
  while (loaded.size > LOADED_LIMIT) {
    const oldest = loaded.values().next().value;
    if (oldest === undefined) break;
    loaded.delete(oldest);
  }
}

/**
 * 把一张代理图片纳入调度池预载。
 * resolve 原始 URL = 成功；resolve null = 失败 / 被取消。非代理 URL 不排队，直接原样返回。
 */
export function scheduleProxyImage(
  url: string,
  options: ProxyImageScheduleOptions = {},
): Promise<string | null> {
  const { priority = "high", signal, load } = options;

  if (!isProxyImageUrl(url)) return Promise.resolve(url);
  if (loaded.has(url)) return Promise.resolve(url);

  const existing = inflight.get(url);
  if (existing) return existing;

  const job: QueuedJob = { url, priority, load, signal, resolve: () => {} };
  const promise = new Promise<string | null>((resolve) => {
    job.resolve = resolve;
  });
  inflight.set(url, promise);

  const cancel = (): void => cancelQueued(job);
  if (signal) {
    if (signal.aborted) {
      cancel();
    } else {
      job.abortListener = cancel;
      signal.addEventListener("abort", cancel, { once: true });
    }
  }

  queueFor(priority).push(job);
  pump();
  return promise;
}

/** 排队中的任务：直接丢弃并按取消收口；在跑任务走 activeControllers abort */
function cancelQueued(job: QueuedJob): void {
  for (const queue of [highQueue, lowQueue]) {
    const index = queue.indexOf(job);
    if (index !== -1) {
      queue.splice(index, 1);
      settle(job, null);
      return;
    }
  }
  const controller = activeControllers.get(job.url);
  if (controller) controller.abort();
}

function pump(): void {
  while (active < concurrency) {
    const job = takeNext();
    if (!job) return;
    start(job);
  }
}

function start(job: QueuedJob): void {
  active += 1;
  const controller = new AbortController();
  activeControllers.set(job.url, controller);

  const onSignalAbort = (): void => controller.abort();
  if (job.signal) {
    if (job.signal.aborted) {
      controller.abort();
    } else {
      job.signal.addEventListener("abort", onSignalAbort, { once: true });
    }
  }

  const run = job.load ?? ((u, signal) => loadWithBrowserImage(u, signal, job.priority));
  void run(job.url, controller.signal).then(
    (ok) => finish(job, onSignalAbort, ok),
    () => finish(job, onSignalAbort, false),
  );
}

function finish(
  job: QueuedJob,
  onSignalAbort: () => void,
  ok: boolean,
): void {
  active -= 1;
  activeControllers.delete(job.url);
  if (job.signal) job.signal.removeEventListener("abort", onSignalAbort);

  if (ok) addLoaded(job.url);
  settle(job, ok ? job.url : null);
  pump();
}

function settle(job: QueuedJob, result: string | null): void {
  inflight.delete(job.url);
  if (job.abortListener && job.signal) {
    job.signal.removeEventListener("abort", job.abortListener);
  }
  job.resolve(result);
}

/** 把某张图从「已加载」集合移除：重取前调用，避免命中缓存跳过新请求。 */
export function invalidateProxyImage(url: string): void {
  loaded.delete(url);
}

/**
 * 全量清空（登出 / 测试重置）：排队丢弃、在跑 abort、清空在途与已加载集合。
 */
export function resetProxyImageScheduler(): void {
  for (const controller of activeControllers.values()) controller.abort();
  activeControllers.clear();
  highQueue = [];
  lowQueue = [];
  active = 0;
  inflight.clear();
  loaded.clear();
}
