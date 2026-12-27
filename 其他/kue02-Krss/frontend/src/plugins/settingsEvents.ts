/**
 * 插件设置 / 站点凭证变更的通用广播（取代「按插件 id 判断后整页刷新」的旧做法）。
 *
 * 背景：以前 bridge 里写死「bilicomments 保存 bili_cookie 后 location.reload()」，
 * 让宿主知道「某个插件的设置变了、可能需要刷新自己依赖的东西」。那是按插件 id 分支，
 * 违反「零特殊对待」。现在换成通用事件：
 *
 *   - 写入方（bridge / 设置段）成功后调 `emitPluginSettingsChanged`；
 *   - 需要跟随变化的宿主模块（例如播放器在 Cookie 变更后重取流）自行订阅，
 *     自己按 detail 里的 keys 判断该不该刷新，不需要宿主认识具体插件。
 *
 * detail.keys 是本次变更的键（插件设置键或 `site.<site>.<field>` 站点键）。
 */
export const PLUGIN_SETTINGS_CHANGED_EVENT = "krss:plugin-settings-changed";

export type PluginSettingsChangedDetail = {
  pluginId: string;
  keys: string[];
};

/** 广播一次设置变更（没有 window 的环境——如测试/SSR——直接忽略） */
export function emitPluginSettingsChanged(
  detail: PluginSettingsChangedDetail,
): void {
  if (typeof window === "undefined") return;
  window.dispatchEvent(
    new CustomEvent<PluginSettingsChangedDetail>(PLUGIN_SETTINGS_CHANGED_EVENT, {
      detail,
    }),
  );
}

/** 订阅设置变更，返回取消订阅函数 */
export function onPluginSettingsChanged(
  handler: (detail: PluginSettingsChangedDetail) => void,
): () => void {
  if (typeof window === "undefined") return () => undefined;
  const listener = (event: Event) => {
    const detail = (event as CustomEvent<PluginSettingsChangedDetail>).detail;
    if (detail) handler(detail);
  };
  window.addEventListener(PLUGIN_SETTINGS_CHANGED_EVENT, listener);
  return () =>
    window.removeEventListener(PLUGIN_SETTINGS_CHANGED_EVENT, listener);
}
