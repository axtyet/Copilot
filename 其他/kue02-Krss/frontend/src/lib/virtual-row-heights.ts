/**
 * 虚拟列表「行高实测缓存」。
 *
 * 社媒卡片的真实高度差异极大（正文 + 图片/视频，实测 112~1365px）。虚拟列表
 * 用固定 estimate（如 700px）预排时，在 measureElement 回填真实高度之前，短卡会
 * 留下大空隙、高卡会压到下一张上（用户反馈的「条目重叠 / 一块大一块小」）。
 *
 * 这里按「列表键 + 条目 id」记住每一行已经量到的真实高度：
 * - 同一行再次挂载（切走再切回、虚拟列表回收后重排）时 estimate 直接命中真实值；
 * - 没见过的行用本列表已测行高的均值兜底，比固定 700px 更接近实际。
 *
 * 纯内存实现：进程内跨 feed/视图共享，刷新页面后清零（刷新首屏仍按均值近似，
 * 由 measureElement 快速校正，可接受）。不做持久化，避免 localStorage 写入/SSR 复杂度。
 */
interface ListHeights {
  /** 已测行数（淘汰时同步减除，保证与 h.size 一致） */
  n: number;
  /** 已测行高总和（均值 = sum / n；淘汰时同步减除，避免均值漂移） */
  sum: number;
  /** 条目 id -> 实测高度（px） */
  h: Map<string, number>;
}

const store = new Map<string, ListHeights>();

/** 单个列表最多记住多少行，超出后丢弃最早记录的一部分（防内存无界增长）。 */
const PER_LIST_LIMIT = 2000;

/** 取某行的实测高度；没有则返回 undefined。 */
export function getRowHeight(
  scrollKey: string,
  entryId: string,
): number | undefined {
  return store.get(scrollKey)?.h.get(entryId);
}

/** 本列表已测行高的均值；没有任何测量时返回调用方给的兜底值。 */
export function getListAverage(scrollKey: string, fallback: number): number {
  const bucket = store.get(scrollKey);
  if (!bucket || bucket.n === 0) return fallback;
  return Math.round(bucket.sum / bucket.n);
}

/** 记录某一行的实测高度（重复测量按替换差更新总和）。非法值直接忽略。 */
export function recordRowHeight(
  scrollKey: string,
  entryId: string,
  height: number,
): void {
  if (!Number.isFinite(height) || height < 1 || height > 20000) return;

  let bucket = store.get(scrollKey);
  if (!bucket) {
    bucket = { n: 0, sum: 0, h: new Map() };
    store.set(scrollKey, bucket);
  }

  const previous = bucket.h.get(entryId);
  if (previous !== undefined) {
    // 同一行重新测量：只更新总和里的这一项差值，不改变样本数。
    bucket.sum += height - previous;
  } else {
    bucket.n += 1;
    bucket.sum += height;
  }
  bucket.h.set(entryId, height);

  if (bucket.h.size > PER_LIST_LIMIT) {
    // 淘汰最早的若干行：必须同时从 n / sum 里减除，否则均值会漂移，
    // 且被淘汰的 id 再次测量时会被当成新样本二次计入。
    const overflow = bucket.h.size - PER_LIST_LIMIT;
    const drop = Math.max(overflow, Math.floor(PER_LIST_LIMIT * 0.25));
    const keys = bucket.h.keys();
    for (let i = 0; i < drop; i += 1) {
      const next = keys.next();
      if (next.done) break;
      const evicted = bucket.h.get(next.value);
      if (evicted !== undefined) {
        bucket.sum -= evicted;
        bucket.n -= 1;
      }
      bucket.h.delete(next.value);
    }
  }
}

/** 测试用：清空所有缓存，避免用例之间互相污染。 */
export function __resetVirtualRowHeightsForTest(): void {
  store.clear();
}
