/**
 * 宿主效果 `screen.write`：把插件交来的整页显示参数写进宿主 `screenEffect` 设置。
 *
 * 这是**宿主文件**（不是插件代码）：插件只交中性参数（基色 / 强度 / 纸纹 / 压暗 / 灰度），
 * 归一与夹取全在 `model.ts`；宿主不认识 Papiro 的色调 / 面板语义。
 *
 * 与 `theme.write` 同一套注册表：`apply` 落设置、`isApplied` 推导「已生效」、
 * `read` 把当前持久化入参回传给 bridge 读取。
 */
import { getUISettings, setUISetting } from "@/hooks/useUISettings";
import {
  registerHostEffect,
  type HostEffectResult,
} from "@/plugins/host-effects";
import {
  normalizeScreenEffect,
  type ScreenEffectState,
} from "./model";

/** 数值比对容差（强度 / 颗粒 / 压暗）。 */
const TOLERANCE = 1e-3;

function sameNumber(a: number, b: number): boolean {
  return Math.abs(a - b) < TOLERANCE;
}

/** 归一并落设置，回三个计数（始终成功 1 条；非法字段在归一内被夹取 / 回落）。 */
export function applyScreenWrite(raw: unknown): HostEffectResult {
  const state = normalizeScreenEffect(raw, { defaultEnabled: true });
  setUISetting("screenEffect", state);
  return { applied: 1, skipped: 0, failed: 0 };
}

/**
 * 「已生效」= 当前持久化状态与入参归一后一致：enabled / grayscale 布尔，
 * tint 小写比对，数值容差 1e-3。
 */
export function isScreenEffectApplied(input: unknown): boolean {
  const current = getUISettings().screenEffect;
  const candidate = normalizeScreenEffect(input, { defaultEnabled: true });
  return (
    current.enabled === candidate.enabled &&
    current.tint.toLowerCase() === candidate.tint.toLowerCase() &&
    sameNumber(current.intensity, candidate.intensity) &&
    sameNumber(current.grain, candidate.grain) &&
    sameNumber(current.dim, candidate.dim) &&
    current.grayscale === candidate.grayscale
  );
}

/** 当前持久化的效果入参（纯 JSON 副本，供 bridge `read` 回传）。 */
export function readScreenEffect(): ScreenEffectState {
  return { ...getUISettings().screenEffect };
}

registerHostEffect<unknown>({
  effect: "screen.write",
  capability: "screen.write",
  async apply(input) {
    return applyScreenWrite(input);
  },
  isApplied: isScreenEffectApplied,
  read: readScreenEffect,
});
