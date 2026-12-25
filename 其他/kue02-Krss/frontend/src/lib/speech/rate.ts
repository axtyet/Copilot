/**
 * 朗读语速取值（设置页与播放条共用，避免两处列表不一致）。
 */
export const SPEECH_RATES = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2] as const;

/** OpenAI Realtime API 允许的最大语速（与后端 ttsRealtimeMaxSpeed 保持一致）。 */
export const REALTIME_MAX_SPEECH_RATE = 1.5;

/** Realtime 路径可选的语速：不超过后端允许的最大值（不出现 1.75 / 2）。 */
export const REALTIME_SPEECH_RATES = SPEECH_RATES.filter(
  (rate) => rate <= REALTIME_MAX_SPEECH_RATE,
);

/** 供 Select 使用的字符串枚举（HeroUI Select 以字符串为键）。 */
export const SPEECH_RATE_OPTIONS = SPEECH_RATES.map((r) => String(r));

/** 按当前是否走 Realtime 返回可选项（Realtime 上限 1.5×，其他路径保持原列表）。 */
export function speechRatesForRoute(realtime: boolean): readonly number[] {
  return realtime ? REALTIME_SPEECH_RATES : SPEECH_RATES;
}

/**
 * 把历史保存的语速对齐到当前路由的可选项：
 * Realtime 路径只允许 ≤1.5×，旧设置里的 1.75/2 在前端展示与播放时统一落到 1.5×；
 * 后端对越界 speed 直接 400，不做静默夹值。
 */
export function normalizeSpeechRateForRoute(
  rate: number,
  realtime: boolean,
): number {
  if (!realtime) return rate;
  return rate > REALTIME_MAX_SPEECH_RATE ? REALTIME_MAX_SPEECH_RATE : rate;
}