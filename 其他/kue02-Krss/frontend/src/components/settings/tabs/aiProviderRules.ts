import type { AIProvider } from "@/types/settings";

/**
 * typesafe 只提供质量打分（System One）接口，不能作「当前使用」提供商
 * （当前使用会驱动翻译/摘要/自动化等 chat 补全场景）。
 */
export function canBeActiveProvider(provider: AIProvider): boolean {
  return provider !== "typesafe";
}

/**
 * 保存提供商后应设为「当前使用」的 id。
 * 新增普通提供商时设为它自己；**新增 typesafe 时保持原 activeProviderId 不变**
 * （否则保存会因 typesafe 不能当当前使用而失败）；编辑现有提供商不改当前使用。
 */
export function nextActiveAfterProviderSave(
  isNew: boolean,
  provider: AIProvider,
  newId: string,
  activeId: string,
): string {
  return isNew && canBeActiveProvider(provider) ? newId : activeId;
}
