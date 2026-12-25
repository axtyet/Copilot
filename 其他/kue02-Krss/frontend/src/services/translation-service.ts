import { streamBatchTranslate, type BatchTranslateArticle } from "@/api";
import { translationActions } from "@/stores/translation-store";

// Track in-flight requests to prevent duplicate calls
const inFlightRequests = new Map<string, Promise<void>>();
// 跨池共享：这些条目正被某个池的批次翻译中（isArticleTranslating / translateArticle 依赖它）。
// 由下面所有池的条目集合并出来，避免某个池结束时把别的池正在翻的 id 一起删掉。
const inFlightBatchArticles = new Set<string>();
// 每个池各自持有的 AbortController：不同池互不 abort；同池再次调用只 abort 自己上一批。
const batchAbortControllers = new Map<string, AbortController>();
// 每个池「当前批次」登记的条目集合。它是 inFlightBatchArticles 的组成来源，
// 用「池 → 集合」而不是全局引用计数，是为了让每个批次的 finally 只按身份清理自己那份。
const poolBatchArticles = new Map<string, Set<string>>();

/** 按各池登记的条目集合重新合并出跨池的 inFlightBatchArticles（幂等）。 */
function recomputeInFlightBatchArticles(): void {
  inFlightBatchArticles.clear();
  for (const ids of poolBatchArticles.values()) {
    for (const id of ids) inFlightBatchArticles.add(id);
  }
}

interface TranslateArticleParams {
  articleId: string;
  title: string;
  summary: string | null;
  content: string;
  isReadability?: boolean;
  targetLanguage: string;
}

/**
 * Translate a full article using the block-based translation API.
 * This is for detail view where we need full content translation.
 */
export async function translateArticle(
  params: TranslateArticleParams,
  signal?: AbortSignal,
): Promise<void> {
  const { articleId, isReadability } = params;
  const requestKey = `${articleId}-${isReadability ? "readability" : "normal"}`;

  // Skip if article is being translated in batch
  if (inFlightBatchArticles.has(articleId)) {
    return;
  }

  // Return existing in-flight request if any
  const existingRequest = inFlightRequests.get(requestKey);
  if (existingRequest) {
    return existingRequest;
  }

  // Note: Content translation uses the existing streamTranslateBlocks API
  // This function is just for tracking purposes
  const request = (async () => {
    // The actual translation is handled by the component using streamTranslateBlocks
    // This service just tracks the in-flight status
  })();

  inFlightRequests.set(requestKey, request);

  // Clean up on abort
  if (signal) {
    signal.addEventListener(
      "abort",
      () => {
        inFlightRequests.delete(requestKey);
      },
      { once: true },
    );
  }

  return request;
}

/**
 * Mark an article as being translated (for content translation).
 * Call this when starting content translation to prevent duplicate batch translations.
 */
export function markArticleTranslating(
  articleId: string,
  isReadability: boolean,
): void {
  const requestKey = `${articleId}-${isReadability ? "readability" : "normal"}`;
  inFlightRequests.set(requestKey, Promise.resolve());
}

/**
 * Mark an article as done translating.
 */
export function markArticleTranslated(
  articleId: string,
  isReadability: boolean,
): void {
  const requestKey = `${articleId}-${isReadability ? "readability" : "normal"}`;
  inFlightRequests.delete(requestKey);
}

/**
 * Check if an article is currently being translated.
 */
export function isArticleTranslating(articleId: string): boolean {
  return (
    inFlightRequests.has(`${articleId}-normal`) ||
    inFlightRequests.has(`${articleId}-readability`) ||
    inFlightBatchArticles.has(articleId)
  );
}

/**
 * 取消**指定池**在飞的批量翻译（abort + 清理该池登记）。
 * 其它池不受影响。
 */
export function cancelBatchTranslations(poolKey: string): void {
  const controller = batchAbortControllers.get(poolKey);
  if (controller) {
    controller.abort();
    batchAbortControllers.delete(poolKey);
  }
  // 被取消批次的 finally 会因「池里已不是自己这份」而跳过清理，这里同步清掉该池登记，
  // 保证 inFlightBatchArticles 立刻反映「这些条目不再有在飞批次」。
  if (poolBatchArticles.delete(poolKey)) {
    recomputeInFlightBatchArticles();
  }
}

/**
 * Cancel all pending batch translations.
 * Call this when switching lists to prevent stale requests.
 * 保留原语义：abort **所有池** + 清空跨池在飞集合。
 */
export function cancelAllBatchTranslations(): void {
  for (const controller of batchAbortControllers.values()) {
    controller.abort();
  }
  batchAbortControllers.clear();
  poolBatchArticles.clear();
  inFlightBatchArticles.clear();
}

/**
 * Translate multiple articles' titles and summaries (for list view).
 * Uses NDJSON streaming - updates store as each translation completes.
 *
 * `poolKey` 把批翻按视图隔离：不同池各持一个 AbortController，互不打断；
 * 同一池再次调用仍会 abort 自己上一批（保持旧语义）。默认 `"list"`，
 * 现有两个调用方（EntryList / useAITranslation）不传时行为与改动前一致。
 */
export async function translateArticlesBatch(
  articles: Array<{ id: string; title: string; summary: string | null }>,
  targetLanguage: string,
  poolKey = "list",
): Promise<void> {
  // 同一池再调：只 abort 自己上一批（池之间各持 controller，互不影响）
  const previousController = batchAbortControllers.get(poolKey);
  if (previousController) {
    previousController.abort();
    batchAbortControllers.delete(poolKey);
  }
  // 清掉本池上一批的条目登记；旧批次的 finally 会凭身份判断跳过，不会误删新批次
  if (poolBatchArticles.delete(poolKey)) {
    recomputeInFlightBatchArticles();
  }

  // Filter out articles already being translated (only check content translations)
  const articlesToTranslate = articles.filter(
    (a) =>
      !inFlightRequests.has(`${a.id}-normal`) &&
      !inFlightRequests.has(`${a.id}-readability`),
  );

  if (articlesToTranslate.length === 0) return;

  // Create new AbortController for this pool
  const controller = new AbortController();
  batchAbortControllers.set(poolKey, controller);
  const signal = controller.signal;

  // 本批次自己的条目集合（去重后登记到该池）
  const myArticleIds = new Set(articlesToTranslate.map((a) => a.id));
  poolBatchArticles.set(poolKey, myArticleIds);
  recomputeInFlightBatchArticles();

  try {
    // Convert to API format
    const apiArticles: BatchTranslateArticle[] = articlesToTranslate.map(
      (a) => ({
        id: a.id,
        title: a.title,
        summary: a.summary ?? "",
      }),
    );

    // Stream results and update store
    for await (const result of streamBatchTranslate(apiArticles, signal)) {
      translationActions.set(result.id, targetLanguage, {
        title: result.title,
        summary: result.summary,
      });
      // 记录这条「摘要」译文实际用的提供商/模型：列表卡片徽标完成态据此显示
      // 「提供商（· 模型）」。后端缓存命中时也会带回上次的值。
      if (result.provider || result.model) {
        translationActions.setStatus(result.id, targetLanguage, {
          summary: {
            state: "done",
            provider: result.provider,
            model: result.model,
          },
        });
      }
    }
  } finally {
    // 取消（abort）不是「翻译失败」：不额外包裹 catch，错误原样向上抛，
    // 调用方按 AbortError 跳过失败态，避免切列表/重发批次时误标「翻译失败」。
    // 只清理**本批次**：若同池已被新批次接管（controller 已换人），交给新批次负责。
    if (batchAbortControllers.get(poolKey) === controller) {
      batchAbortControllers.delete(poolKey);
      if (poolBatchArticles.get(poolKey) === myArticleIds) {
        poolBatchArticles.delete(poolKey);
        recomputeInFlightBatchArticles();
      }
    }
  }
}
