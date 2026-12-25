/**
 * 朗读语速取值（设置页与播放条共用，避免两处列表不一致）。
 */
export const SPEECH_RATES = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2] as const;

/** 供 Select 使用的字符串枚举（HeroUI Select 以字符串为键）。 */
export const SPEECH_RATE_OPTIONS = SPEECH_RATES.map((r) => String(r));
