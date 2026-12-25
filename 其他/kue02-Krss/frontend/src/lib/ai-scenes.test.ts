import { describe, expect, it } from "vitest";
import type { TFunction } from "i18next";

import type { AISettings } from "@/types/settings";
import {
  describeEffectiveAIScene,
  resolveEffectiveAIScene,
} from "./ai-scenes";

function makeSettings(overrides: Partial<AISettings> = {}): AISettings {
  return {
    provider: "compatible",
    apiKey: "sk-main-masked",
    baseUrl: "",
    model: "deepseek-chat",
    requestOptions: {},
    summaryLanguage: "zh-CN",
    translateChannel: "",
    translateChannels: [],
    fallbackToModel: true,
    useProxy: false,
    autoTranslate: false,
    autoSummary: false,
    qualityRescoreOnFullText: true,
    rateLimit: 0,
    providers: [
      {
        id: "chat",
        name: "DeepSeek",
        provider: "compatible",
        baseUrl: "https://api.deepseek.com/v1",
        model: "deepseek-chat",
        apiKey: "sk-chat-••••",
      },
      {
        id: "ts",
        name: "TypeSafe",
        provider: "typesafe",
        baseUrl: "https://api.typesafe.ai",
        model: "jev-latest",
        apiKey: "sk-ts-••••",
      },
    ],
    activeProviderId: "chat",
    ...overrides,
  };
}

// 简单插值版 t：只给 describeEffectiveAIScene 用到的 key。
const t = ((key: string, options?: Record<string, unknown>) => {
  if (key === "ai_settings.scene_effective_value") {
    return `${options?.name} · ${options?.model}`;
  }
  return key;
}) as unknown as TFunction<"translation", undefined>;

describe("resolveEffectiveAIScene", () => {
  it("普通场景留空跟随当前使用，显示落到的那张卡", () => {
    const settings = makeSettings();
    expect(resolveEffectiveAIScene(settings, "summary")).toEqual({
      ready: true,
      source: "current",
      provider: "compatible",
      providerName: "DeepSeek",
      model: "deepseek-chat",
    });
  });

  it("场景单独指定 provider:<id>#<model> 优先于当前使用", () => {
    const settings = makeSettings({
      sceneSummary: "provider:chat#deepseek-reasoner",
    });
    expect(resolveEffectiveAIScene(settings, "summary")).toEqual({
      ready: true,
      source: "scene",
      provider: "compatible",
      providerName: "DeepSeek",
      model: "deepseek-reasoner",
    });
  });

  it("场景指向的提供商已被删：回落到当前使用（与后端一致）", () => {
    const settings = makeSettings({ sceneSummary: "provider:gone#x" });
    const effective = resolveEffectiveAIScene(settings, "summary");
    expect(effective.source).toBe("current");
    expect(effective.model).toBe("deepseek-chat");
  });

  it("翻译场景 free：启用免费通道显示只用免费翻译通道，未启用提示不可用", () => {
    expect(
      resolveEffectiveAIScene(
        makeSettings({
          sceneTranslate: "free",
          translateChannels: ["google"],
        }),
        "translate",
      ),
    ).toEqual({ ready: true, source: "free" });
    // 兼容旧字段 translateChannel（单通道旧库）
    expect(
      resolveEffectiveAIScene(
        makeSettings({
          sceneTranslate: "free",
          translateChannels: [],
          translateChannel: "google",
        }),
        "translate",
      ),
    ).toEqual({ ready: true, source: "free" });
    expect(
      resolveEffectiveAIScene(
        makeSettings({ sceneTranslate: "free", translateChannels: [] }),
        "translate",
      ),
    ).toEqual({ ready: true, source: "free-unavailable" });
  });

  it("摘要场景 free / local 分别显示为免费翻译 + 本地规则、只用本地规则；free 无通道时提示退回本地规则", () => {
    expect(
      resolveEffectiveAIScene(
        makeSettings({
          sceneSummary: "free",
          translateChannels: ["google"],
        }),
        "summary",
      ),
    ).toEqual({ ready: true, source: "free-summary" });
    expect(
      resolveEffectiveAIScene(
        makeSettings({ sceneSummary: "free", translateChannels: [] }),
        "summary",
      ),
    ).toEqual({ ready: true, source: "free-summary-fallback" });
    expect(
      resolveEffectiveAIScene(makeSettings({ sceneSummary: "local" }), "summary"),
    ).toEqual({ ready: true, source: "local" });
  });

  it("当前使用没配模型/密钥时视为未配置", () => {
    expect(
      resolveEffectiveAIScene(
        makeSettings({ model: "", activeProviderId: "" }),
        "summary",
      ),
    ).toMatchObject({ ready: false, source: "none", reason: "unconfigured" });
    expect(
      resolveEffectiveAIScene(makeSettings({ apiKey: "" }), "summary"),
    ).toMatchObject({ ready: false, reason: "unconfigured" });
  });

  it("推荐 · 画像生成：留空跟随当前使用；单独指定普通提供商生效；指向 typesafe 不生效", () => {
    expect(resolveEffectiveAIScene(makeSettings(), "recommendProfile")).toEqual(
      {
        ready: true,
        source: "current",
        provider: "compatible",
        providerName: "DeepSeek",
        model: "deepseek-chat",
      },
    );

    const scene = resolveEffectiveAIScene(
      makeSettings({
        sceneRecommendProfile: "provider:chat#deepseek-reasoner",
      }),
      "recommendProfile",
    );
    expect(scene).toMatchObject({
      ready: true,
      source: "scene",
      model: "deepseek-reasoner",
    });

    expect(
      resolveEffectiveAIScene(
        makeSettings({ sceneRecommendProfile: "provider:ts" }),
        "recommendProfile",
      ),
    ).toMatchObject({ ready: false, reason: "typesafe-not-allowed" });
  });

  it("推荐 · 画像生成：当前使用是 typesafe 的旧库也不生效", () => {
    expect(
      resolveEffectiveAIScene(
        makeSettings({ provider: "typesafe", activeProviderId: "" }),
        "recommendProfile",
      ),
    ).toMatchObject({ ready: false, reason: "typesafe-not-allowed" });
  });

  it("推荐 · 阅读判定：留空 = 不判定（不跟随当前使用）", () => {
    expect(resolveEffectiveAIScene(makeSettings(), "recommendJudge")).toEqual({
      ready: false,
      source: "none",
      reason: "unconfigured",
    });
  });

  it("推荐 · 阅读判定：配置 TypeSafe 才生效；普通聊天提供商不生效", () => {
    expect(
      resolveEffectiveAIScene(
        makeSettings({ sceneRecommendJudge: "provider:ts" }),
        "recommendJudge",
      ),
    ).toEqual({
      ready: true,
      source: "scene",
      provider: "typesafe",
      providerName: "TypeSafe",
      model: "jev-latest",
    });

    expect(
      resolveEffectiveAIScene(
        makeSettings({ sceneRecommendJudge: "provider:chat" }),
        "recommendJudge",
      ),
    ).toMatchObject({ ready: false, reason: "need-typesafe" });
  });

  it("推荐 · 阅读判定：指向的 TypeSafe 提供商已被删视为未配置", () => {
    expect(
      resolveEffectiveAIScene(
        makeSettings({ sceneRecommendJudge: "provider:gone" }),
        "recommendJudge",
      ),
    ).toMatchObject({ ready: false, source: "none", reason: "unconfigured" });
  });

  it("所选提供商没配模型时提示 missing-model", () => {
    const settings = makeSettings({
      providers: [
        {
          id: "empty",
          name: "Empty",
          provider: "compatible",
          baseUrl: "",
          model: "",
          apiKey: "k",
        },
      ],
      sceneRecommendProfile: "provider:empty",
    });
    expect(
      resolveEffectiveAIScene(settings, "recommendProfile"),
    ).toMatchObject({ ready: false, reason: "missing-model" });
  });
});

describe("describeEffectiveAIScene", () => {
  it("就绪时输出 提供商名 · 模型，未就绪时输出对应原因", () => {
    expect(
      describeEffectiveAIScene(
        {
          ready: true,
          source: "scene",
          providerName: "DeepSeek",
          model: "deepseek-chat",
        },
        t,
      ),
    ).toBe("DeepSeek · deepseek-chat");
    expect(
      describeEffectiveAIScene({ ready: true, source: "free" }, t),
    ).toBe("ai_settings.scene_translate_free");
    expect(
      describeEffectiveAIScene({ ready: true, source: "free-unavailable" }, t),
    ).toBe("ai_settings.scene_translate_free_unavailable");
    expect(
      describeEffectiveAIScene({ ready: true, source: "free-summary" }, t),
    ).toBe("ai_settings.scene_summary_free");
    expect(
      describeEffectiveAIScene(
        { ready: true, source: "free-summary-fallback" },
        t,
      ),
    ).toBe("ai_settings.scene_summary_free_unavailable");
    expect(
      describeEffectiveAIScene({ ready: true, source: "local" }, t),
    ).toBe("ai_settings.scene_summary_local");
    expect(
      describeEffectiveAIScene(
        { ready: false, source: "none", reason: "unconfigured" },
        t,
      ),
    ).toBe("ai_settings.effective_unconfigured");
    expect(
      describeEffectiveAIScene(
        { ready: false, source: "scene", reason: "need-typesafe" },
        t,
      ),
    ).toBe("ai_settings.effective_not_typesafe");
    expect(
      describeEffectiveAIScene(
        { ready: false, source: "scene", reason: "typesafe-not-allowed" },
        t,
      ),
    ).toBe("ai_settings.effective_forbids_typesafe");
    expect(
      describeEffectiveAIScene(
        { ready: false, source: "scene", reason: "missing-model" },
        t,
      ),
    ).toBe("ai_settings.effective_missing_model");
  });
});
