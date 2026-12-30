/**
 * 整页显示效果层 · 状态模型与纯函数。
 *
 * 宿主只存**中性显示参数**（染色基色 / 强度 / 纸纹 / 压暗 / 灰度），不认识任何具体
 * 色调 / 面板语义；色调与面板由独立插件（`paper-screen`）经 `screen.write` 效果下发。
 *
 * 视觉换算口径对齐 Papiro 的叠加顺序：去色 → 纸纹 → 染色乘算 → 压暗。
 */

/** 整页显示效果状态（持久化进 `ui.shared`，跨设备同步）。 */
export interface ScreenEffectState {
  /** 是否启用整页效果；false 时下面的参数全部不生效。 */
  enabled: boolean;
  /** 染色基色 `#rrggbb`（白 `#ffffff` = 不染色）。 */
  tint: string;
  /** 染色强度 0..1。 */
  intensity: number;
  /** 纸纹颗粒 0..1。 */
  grain: number;
  /** 压暗 0..0.85（绝不压到纯黑）。 */
  dim: number;
  /** 是否整页灰度。 */
  grayscale: boolean;
}

/** 中性默认：效果关闭，不染色、无纸纹、不压暗、不去色。 */
export const SCREEN_EFFECT_DEFAULT: ScreenEffectState = {
  enabled: false,
  tint: "#ffffff",
  intensity: 1,
  grain: 0,
  dim: 0,
  grayscale: false,
};

/** 压暗上限：留一条底，绝不压到纯黑。 */
export const SCREEN_EFFECT_DIM_MAX = 0.85;

const HEX_6_RE = /^#[0-9a-fA-F]{6}$/;

function clamp01(value: unknown): number {
  const n = typeof value === "number" ? value : Number(value);
  if (!Number.isFinite(n)) return 0;
  return Math.min(1, Math.max(0, n));
}

/**
 * 归一粒整页效果入参。
 *
 * 非对象返回中性默认（`enabled` 按 `opts.defaultEnabled`：效果入参缺省视为 true，
 * 设置回读缺省视为 false）；`tint` 只接受 6 位 hex，非法回落 `#ffffff`；
 * `intensity` / `grain` 夹到 [0,1]，`dim` 夹到 [0,0.85]；`grayscale` 取布尔；
 * 缺失字段用中性默认补齐。
 */
export function normalizeScreenEffect(
  raw: unknown,
  opts?: { defaultEnabled?: boolean },
): ScreenEffectState {
  const defaultEnabled = opts?.defaultEnabled === true;
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    return { ...SCREEN_EFFECT_DEFAULT, enabled: defaultEnabled };
  }
  const record = raw as Record<string, unknown>;

  const tint =
    typeof record.tint === "string" && HEX_6_RE.test(record.tint)
      ? record.tint.toLowerCase()
      : SCREEN_EFFECT_DEFAULT.tint;

  // 缺失字段用中性默认；显式给出的值再夹取（非有限值回落 0）。
  const intensity =
    record.intensity === undefined
      ? SCREEN_EFFECT_DEFAULT.intensity
      : clamp01(record.intensity);
  const grain = record.grain === undefined ? 0 : clamp01(record.grain);
  const dim =
    record.dim === undefined
      ? 0
      : Math.min(SCREEN_EFFECT_DIM_MAX, Math.max(0, clamp01(record.dim)));

  return {
    enabled: typeof record.enabled === "boolean" ? record.enabled : defaultEnabled,
    tint,
    intensity,
    grain,
    dim,
    grayscale: record.grayscale === true,
  };
}

/** 解析 `#rrggbb` 为 0..255 的三通道；非法值返回 null。 */
function parseHex(tint: string): [number, number, number] | null {
  if (!HEX_6_RE.test(tint)) return null;
  const value = tint.slice(1);
  const r = parseInt(value.slice(0, 2), 16);
  const g = parseInt(value.slice(2, 4), 16);
  const b = parseInt(value.slice(4, 6), 16);
  return [r, g, b];
}

function toHex(channel: number): string {
  return Math.round(channel).toString(16).padStart(2, "0");
}

/**
 * 染色层背景色：Papiro 的「向白混合后 multiply」口径——
 * 每通道 `255 * (1 - intensity * (1 - c/255))`。
 * 强度为 0 或基色为白时结果仍是纯白（染色层不渲染）。
 */
export function screenEffectTintColor(state: ScreenEffectState): string {
  const channels = parseHex(state.tint);
  if (!channels) return "#ffffff";
  const intensity = clamp01(state.intensity);
  const [r, g, b] = channels;
  const mix = (c: number): number =>
    255 * (1 - intensity * (1 - c / 255));
  return `#${toHex(mix(r))}${toHex(mix(g))}${toHex(mix(b))}`;
}

/** 纸纹层不透明度 = 颗粒 × 0.22。 */
export function screenEffectGrainOpacity(state: ScreenEffectState): number {
  return clamp01(state.grain) * 0.22;
}

/** 压暗层不透明度 = 压暗值。 */
export function screenEffectDimOpacity(state: ScreenEffectState): number {
  return Math.min(SCREEN_EFFECT_DIM_MAX, Math.max(0, clamp01(state.dim)));
}

/** 是否有任何可见效果：启用且（灰度 / 纸纹 / 压暗 / 染色任一非中性）。 */
export function isScreenEffectVisible(state: ScreenEffectState): boolean {
  if (!state.enabled) return false;
  if (state.grayscale) return true;
  if (clamp01(state.grain) > 0) return true;
  if (screenEffectDimOpacity(state) > 0) return true;
  return screenEffectTintColor(state) !== "#ffffff";
}
