/**
 * 云端朗读缺省值与路由判定的前端纯函数（issue #16）。
 *
 * 与后端 service.RouteTTS / DefaultTTSModel 保持同一口径：
 * - OpenAI 官方端点（api.openai.com）缺省走 Realtime API 的 gpt-realtime-2.1-mini；
 * - 其余 OpenAI 兼容 / 自建服务缺省沿用 /audio/speech 的 tts-1。
 *
 * 这里只做 host 判定与缺省值计算，不发请求、不读设置。
 */

export const REALTIME_DEFAULT_MODEL = "gpt-realtime-2.1-mini";
export const LEGACY_SPEECH_DEFAULT_MODEL = "tts-1";
export const DEFAULT_TTS_VOICE = "alloy";

/** Realtime API 内置可用音色（nova/onyx/fable 不在其中）。 */
export const REALTIME_VOICES = [
	"alloy",
	"ash",
	"ballad",
	"coral",
	"echo",
	"sage",
	"shimmer",
	"verse",
	"marin",
	"cedar",
] as const;

/** 判断 baseURL 是否指向 OpenAI 官方端点（api.openai.com，忽略端口与路径）。 */
export function isOpenAIOfficialHost(
	baseUrl: string | null | undefined,
): boolean {
	if (!baseUrl) return false;
	try {
		return new URL(baseUrl).hostname === "api.openai.com";
	} catch {
		return false;
	}
}

/** 2027-01-06 从 OpenAI 标准 API 下线的 /audio/speech 模型（与后端 legacySpeechModels 一致）。 */
export const LEGACY_SPEECH_MODELS = [
	"tts-1",
	"tts-1-hd",
	"gpt-4o-mini-tts",
	"gpt-4o-mini-tts-2025-03-20",
	"gpt-4o-mini-tts-2025-12-15",
] as const;

/** 判断模型名是否显式指向 Realtime API 模型（gpt-realtime 前缀，大小写不敏感）。 */
export function isRealtimeModel(model: string | null | undefined): boolean {
	return (model ?? "").trim().toLowerCase().startsWith("gpt-realtime");
}

/**
 * 判断一次云端朗读实际是否会走 Realtime 路径（与后端 service.RouteTTS 同口径）：
 * - 模型显式以 gpt-realtime 开头 → Realtime；
 * - 官方端点 + 下线清单旧模型（或模型留空，此时缺省即 Realtime 模型）→ Realtime；
 * - 其余（兼容服务默认 tts-1、官方端点显式自定义模型）→ /audio/speech。
 */
export function usesRealtimeTTS(
	baseUrl: string | null | undefined,
	model: string | null | undefined,
): boolean {
	const trimmedModel = (model ?? "").trim();
	if (isRealtimeModel(trimmedModel)) return true;
	if (!isOpenAIOfficialHost(baseUrl)) return false;
	const effectiveModel = trimmedModel || defaultTTSModelForBaseUrl(baseUrl);
	if (isRealtimeModel(effectiveModel)) return true;
	const lower = effectiveModel.toLowerCase();
	return (LEGACY_SPEECH_MODELS as readonly string[]).includes(lower);
}

/** 按上游 baseURL 返回缺省 TTS 模型：官方端点 → Realtime 模型，其余 → tts-1。 */
export function defaultTTSModelForBaseUrl(
	baseUrl: string | null | undefined,
): string {
	return isOpenAIOfficialHost(baseUrl)
		? REALTIME_DEFAULT_MODEL
		: LEGACY_SPEECH_DEFAULT_MODEL;
}
