import type { SyncFeedField } from "./types";

/** 插件声明的同步源额外字段是否用于编辑/批量设置（contexts 缺省视为 ["edit"]）。 */
export function fieldShowsInEdit(field: SyncFeedField): boolean {
  const contexts = field.contexts ?? ["edit"];
  return contexts.includes("edit");
}