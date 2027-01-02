import type { TFunction } from "i18next";

import type { AIProviderConfig, AISettings } from "@/types/settings";

/** AI 设置「分场景模型」里的场景标识（与后端 ai.scene_* 键一一对应）。 */
export type AISceneKey =
  | "translate"
  | "summary"
  | "automation"
  | "quality"
  | "recommendProfile"
  | "recommendJudge"
  | "embedding";

/** 场景当前实际生效的提供商与模型（给设置页 / 推荐视图的文本提示用）。 */
export interface EffectiveAIScene {
  /** 配了可用模型、并且该场景允许这种提供商 */
  ready: boolean;
  /** scene=场景单独指定；current=跟随当前使用；free=翻译只用免费通道；free-summary=摘要免费翻译+本地规则；local=摘要只用本地规则；
   *  free-unavailable / free-summary-fallback=选了只用免费但未启用任何免费通道（翻译会报错 / 摘要退回原文本地规则）；none=未配置/不生效 */
  source:
    | "scene"
    | "current"
    | "free"
    | "free-summary"
    | "local"
    | "free-unavailable"
    | "free-summary-fallback"
    | "none";
  provider?: string;
  providerName?: string;
  model?: string;
  /** 未就绪原因：unconfigured=没配；missing-model=所选提供商没配模型；need-typesafe=该场景只接受 TypeSafe；typesafe-not-allowed=该场景不允许 TypeSafe；embedding-provider-not-allowed=语义检索只接受 OpenAI / 兼容提供商 */
  reason?:
    | "unconfigured"
    | "missing-model"
    | "need-typesafe"
    | "typesafe-not-allowed"
    | "embedding-provider-not-allowed";
}

const SCENE_FIELD: Record<AISceneKey, keyof AISettings> = {
  translate: "sceneTranslate",
  summary: "sceneSummary",
  automation: "sceneAutomation",
  quality: "sceneQuality",
  recommendProfile: "sceneRecommendProfile",
  recommendJudge: "sceneRecommendJudge",
  embedding: "sceneEmbedding",
};

function splitSceneValue(value: string): { id: string; model: string } | null {
  if (!value.startsWith("provider:")) return null;
  const after = value.slice("provider:".length);
  const hash = after.indexOf("#");
  if (hash < 0) return { id: after.trim(), model: "" };
  return { id: after.slice(0, hash).trim(), model: after.slice(hash + 1).trim() };
}

function cardName(card: AIProviderConfig): string {
  return card.name || card.provider || "-";
}

function hasFreeTranslateChannels(settings: AISettings): boolean {
  if ((settings.translateChannels ?? []).length > 0) return true;
  return !!settings.translateChannel?.trim();
}

function fromCard(
  card: AIProviderConfig,
  modelOverride: string,
  source: "scene" | "current",
  disallowTypeSafe: boolean,
): EffectiveAIScene {
  const model = modelOverride || card.model;
  if (disallowTypeSafe && card.provider === "typesafe") {
    return {
      ready: false,
      source,
      provider: card.provider,
      providerName: cardName(card),
      reason: "typesafe-not-allowed",
    };
  }
  if (!model) {
    return {
      ready: false,
      source,
      provider: card.provider,
      providerName: cardName(card),
      reason: "missing-model",
    };
  }
  return {
    ready: true,
    source,
    provider: card.provider,
    providerName: cardName(card),
    model,
  };
}

/**
 * 解析某场景「实际生效」的提供商与模型，口径对齐后端 getAIConfigForScene /
 * readingDecisionConfig：
 * - 场景值 provider:<id>[#<model>] 优先；指向的提供商已被删时（阅读判定除外）回落到当前使用；
 * - 「推荐 · 阅读判定」只接受 TypeSafe，留空 = 不判定（不跟随当前使用）；
 * - 「推荐 · 画像生成」只走聊天补全，不能是 TypeSafe；
 * - 其余场景留空 = 跟随当前使用（需要当前使用配了模型与密钥）。
 */
export function resolveEffectiveAIScene(
  settings: AISettings | null | undefined,
  scene: AISceneKey,
): EffectiveAIScene {
  if (!settings) return { ready: false, source: "none", reason: "unconfigured" };
  const raw = settings[SCENE_FIELD[scene]];
  const value = typeof raw === "string" ? raw.trim() : "";
  const providers = (settings.providers ?? []).filter((item) => !item.placeholder);

  // 语义检索 · 向量化：留空 = 不启用（不跟随当前使用）；只接受 openai / compatible（/v1/embeddings）。
  if (scene === "embedding") {
    if (!value) return { ready: false, source: "none", reason: "unconfigured" };
    const parsed = splitSceneValue(value);
    if (!parsed || !parsed.id) return { ready: false, source: "none", reason: "unconfigured" };
    const card = providers.find((item) => item.id === parsed.id);
    if (!card) return { ready: false, source: "none", reason: "unconfigured" };
    if (card.provider !== "openai" && card.provider !== "compatible") {
      return {
        ready: false,
        source: "scene",
        provider: card.provider,
        providerName: cardName(card),
        reason: "embedding-provider-not-allowed",
      };
    }
    return fromCard(card, parsed.model, "scene", false);
  }

  if (scene === "recommendJudge") {
    if (!value) return { ready: false, source: "none", reason: "unconfigured" };
    const parsed = splitSceneValue(value);
    if (!parsed) return { ready: false, source: "none", reason: "unconfigured" };
    const card = providers.find((item) => item.id === parsed.id);
    if (!card) return { ready: false, source: "none", reason: "unconfigured" };
    if (card.provider !== "typesafe") {
      return {
        ready: false,
        source: "scene",
        provider: card.provider,
        providerName: cardName(card),
        reason: "need-typesafe",
      };
    }
    return fromCard(card, parsed.model, "scene", false);
  }

  // 摘要场景特殊模式：free = 免费翻译 + 本地规则；local = 只用本地规则，都不调用 AI 模型。
  // 选了 free 但一个免费通道都没启用时，后端会退回原文本地规则，这里明确提示而不是假装能翻译。
  if (scene === "summary") {
    if (value === "free") {
      return {
        ready: true,
        source: hasFreeTranslateChannels(settings)
          ? "free-summary"
          : "free-summary-fallback",
      };
    }
    if (value === "local") return { ready: true, source: "local" };
  }

  // 翻译行只反映「分场景模型」里的模型兜底配置：运行期若启用了免费翻译通道会优先走
  // 免费通道（见后端 getFreeTranslateChannels），这里不展开免费通道状态（除非场景显式配了 free）。
  if (scene === "translate" && value === "free") {
    return {
      ready: true,
      source: hasFreeTranslateChannels(settings) ? "free" : "free-unavailable",
    };
  }

  if (value) {
    const parsed = splitSceneValue(value);
    if (parsed && parsed.id) {
      const card = providers.find((item) => item.id === parsed.id);
      if (card) {
        return fromCard(card, parsed.model, "scene", scene === "recommendProfile");
      }
      // 提供商被删：后端按「跟随当前使用」处理（阅读判定已在上面单独拦截）。
    }
  }

  const model = settings.model?.trim() ?? "";
  const hasKey = !!settings.apiKey?.trim();
  if (!model || !hasKey) {
    return { ready: false, source: "none", reason: "unconfigured" };
  }
  const active = providers.find((item) => item.id === settings.activeProviderId);
  if (active) {
    const effective = fromCard(
      active,
      "",
      "current",
      scene === "recommendProfile",
    );
    return effective.ready ? { ...effective, model } : effective;
  }
  if (scene === "recommendProfile" && settings.provider === "typesafe") {
    return {
      ready: false,
      source: "current",
      provider: settings.provider,
      providerName: settings.provider,
      reason: "typesafe-not-allowed",
    };
  }
  return {
    ready: true,
    source: "current",
    provider: settings.provider,
    providerName: settings.provider,
    model,
  };
}

/** 场景生效状态的短文本：`提供商名 · 模型` 或未就绪原因。 */
export function describeEffectiveAIScene(
  effective: EffectiveAIScene,
  t: TFunction<"translation", undefined>,
): string {
  if (effective.ready) {
    if (effective.source === "free") {
      return t("ai_settings.scene_translate_free");
    }
    if (effective.source === "free-unavailable") {
      return t("ai_settings.scene_translate_free_unavailable");
    }
    if (effective.source === "free-summary") {
      return t("ai_settings.scene_summary_free");
    }
    if (effective.source === "free-summary-fallback") {
      return t("ai_settings.scene_summary_free_unavailable");
    }
    if (effective.source === "local") {
      return t("ai_settings.scene_summary_local");
    }
    return t("ai_settings.scene_effective_value", {
      name: effective.providerName || effective.provider || "-",
      model: effective.model || "-",
    });
  }
  switch (effective.reason) {
    case "need-typesafe":
      return t("ai_settings.effective_not_typesafe");
    case "typesafe-not-allowed":
      return t("ai_settings.effective_forbids_typesafe");
    case "embedding-provider-not-allowed":
      return t("ai_settings.effective_embedding_provider");
    case "missing-model":
      return t("ai_settings.effective_missing_model");
    default:
      return t("ai_settings.effective_unconfigured");
  }
}
