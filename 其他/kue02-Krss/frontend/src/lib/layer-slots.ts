import type { CSSProperties } from "react";

/**
 * 宿主全局层级槽（z-index 分层干线）。
 *
 * 整页屏幕效果层由 `ScreenEffectLayer` 按 Papiro 顺序「灰度 → 纸纹 → 染色 → 压暗」渲染到
 * body；为了让需要保持本色的宿主浮层（插件模态框等）能插在「纸纹之上、染色/压暗之下」，
 * 在纸纹与染色之间预留通用浮层槽 `screenPanel`。组件只引用槽名（`layerSlotStyle`），
 * 不自己写魔法数字，也不针对任何具体插件写特例。
 */
export const HOST_LAYER_SLOTS = {
  overlay: 100003,
  modal: 100000,
  screenGrayscale: 100020,
  screenGrain: 100021,
  /** 屏幕效果层之间的通用浮层槽：位于灰度 + 纸纹之上、染色 + 压暗之下。 */
  screenPanel: 100022,
  screenTint: 100030,
  screenDim: 100031,
} as const;

export type HostLayerSlotName = keyof typeof HOST_LAYER_SLOTS;

/** 取某个宿主层槽的内联层级样式。 */
export function layerSlotStyle(slot: HostLayerSlotName): CSSProperties {
  return { zIndex: HOST_LAYER_SLOTS[slot] };
}