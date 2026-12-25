import { warmTranslate } from "@/api";
import { resolveEntryAutoTranslate } from "@/lib/auto-translate";
import { translateWorthPrefetching } from "@/services/entry-prefetch-plan";
import { translationActions } from "@/stores/translation-store";
import type { Entry, Feed } from "@/types/api";

/**
 * 一句话摘要的前置翻译：在生成 / 重写摘要之前，先把当前条目（源内容）的翻译任务交代出去。
 *
 * 统一「全文 → 翻译 → 摘要」的顺序：列表预热和右键重写都走这一份，避免重写绕过翻译直接
 * 拿英文原文生成摘要。warm 失败不抛错（后端等不到译文会回退源内容），摘要本身仍继续。
 */
export async function prepareEntryBriefTranslation(
  entry: Entry,
  options: {
    feed?: Feed;
    autoTranslate: boolean;
    targetLanguage: string;
  },
): Promise<void> {
  const { feed, autoTranslate, targetLanguage } = options;
  // 三态统一交给解析器（条目级 > 订阅级 > 全局），不能先用全局开关短路掉订阅覆盖。
  const shouldTranslate = resolveEntryAutoTranslate({
    entry,
    feed,
    aiSettings: { autoTranslate },
  });
  const source = entry.content ?? entry.readableContent ?? "";
  if (
    !shouldTranslate ||
    translationActions.isDisabled(entry.id) ||
    !source.trim()
  ) {
    return;
  }

  let worth: boolean;
  try {
    worth = await translateWorthPrefetching(entry, targetLanguage);
  } catch {
    // 语言检测失败按「可能需要翻译」处理，交给后端判断
    worth = true;
  }
  if (!worth) return;

  try {
    await warmTranslate({
      entryId: entry.id,
      content: source,
      title: entry.title ?? undefined,
      isReadability: false,
    });
  } catch {
    // 网络失败不挡摘要：后端拿不到译文会按「无翻译」回退源内容
  }
}
