import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, cleanup, fireEvent, waitFor, screen, within } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";

import { AISettings } from "./AISettings";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, options?: Record<string, unknown>) => {
      if (key === "ai_settings.scene_effective_value") {
        return `${options?.name} · ${options?.model}`;
      }
      if (key === "ai_settings.scene_effective") {
        return `${key}:${String(options?.value ?? "")}`;
      }
      return key;
    },
  }),
}));

vi.mock("@/components/settings/tabs/MCPServersSection", () => ({
  MCPServersSection: () => null,
}));
vi.mock("@/components/settings/tabs/SpeechSettings", () => ({
  SpeechSettings: () => null,
}));

const {
  getReadingProfile,
  rescoreDecisions,
  learnReadingProfile,
  clearReadingProfileLearned,
  getAISettings,
  updateAISettings,
  testAIConnection,
  listAIModels,
  scoreRecentQuality,
  getQualityHistory,
} = vi.hoisted(() => ({
  getReadingProfile: vi.fn(async () => ({
    learned: "想看：\n- 独立游戏\n不想看：\n- 营销广告",
    learnedAt: "2026-12-23T00:00:00Z",
  })),
  rescoreDecisions: vi.fn(async () => ({ queued: 12 })),
  learnReadingProfile: vi.fn(async () => ({
    learned: "想看：\n- 独立游戏\n- 机械键盘\n不想看：\n- 营销广告",
    learnedAt: "2026-12-24T00:00:00Z",
    positive: 5,
    negative: 1,
  })),
  clearReadingProfileLearned: vi.fn(async () => ({ learned: "", learnedAt: "" })),
  getAISettings: vi.fn(async () => ({
    provider: "openai",
    apiKey: "",
    baseUrl: "",
    model: "gpt-4o-mini",
    requestOptions: {},
    summaryLanguage: "zh-CN",
    translateChannel: "google",
    translateChannels: ["google"],
    fallbackToModel: true,
    useProxy: false,
    autoTranslate: false,
    autoSummary: false,
    qualityRescoreOnFullText: true,
    rateLimit: 0,
    providers: [],
    activeProviderId: "",
  })),
  updateAISettings: vi.fn(async (_payload: Record<string, unknown>) => ({}) as Record<string, unknown>),
  testAIConnection: vi.fn(async () => ({ success: true, message: "ok" })),
  listAIModels: vi.fn(async () => []),
  scoreRecentQuality: vi.fn(async () => ({})),
  getQualityHistory: vi.fn(async () => ({ items: [], total: 0 })),
}));

vi.mock("@/api", () => ({
  ApiError: class extends Error {},
  getReadingProfile,
  rescoreDecisions,
  learnReadingProfile,
  clearReadingProfileLearned,
  getAISettings,
  updateAISettings,
  testAIConnection,
  listAIModels,
  scoreRecentQuality,
  getQualityHistory,
}));

function renderSettings() {
  return render(
    <QueryClientProvider client={new QueryClient()}>
      <AISettings />
    </QueryClientProvider>,
  );
}

beforeEach(() => {
  cleanup();
  getReadingProfile.mockClear();
  rescoreDecisions.mockClear();
  learnReadingProfile.mockClear();
  clearReadingProfileLearned.mockClear();
  getAISettings.mockClear();
  updateAISettings.mockClear();
});

describe("AISettings 自动阅读画像卡片", () => {
  it("只读展示自动画像 learned；不渲染手写 textarea / 保存 / 重新判定按钮", async () => {
    const { container } = renderSettings();
    await waitFor(() => {
      expect(screen.getByTestId("reading-profile-learned")).toBeTruthy();
    });
    expect(
      screen.getByTestId("reading-profile-learned").textContent,
    ).toContain("想看：\n- 独立游戏\n不想看：\n- 营销广告");
    expect(screen.getByText("ai_settings.profile_updated_at", { exact: false })).toBeTruthy();
    // 旧的手写输入与保存 / 重新判定入口已删除
    expect(screen.queryByText("ai_settings.profile_interests")).toBeNull();
    expect(screen.queryByText("ai_settings.profile_skip")).toBeNull();
    expect(screen.queryByText("ai_settings.profile_save")).toBeNull();
    expect(screen.queryByText("ai_settings.profile_rescore")).toBeNull();
    expect(container.querySelector("[data-testid='reading-profile-learned'] textarea")).toBeNull();
  });

  it("画像为空时展示冷启动空态，清空按钮禁用", async () => {
    getReadingProfile.mockResolvedValueOnce({ learned: "", learnedAt: "" });
    renderSettings();
    await waitFor(() => {
      expect(screen.getByText("ai_settings.profile_learned_empty")).toBeTruthy();
    });
    const clearButton = screen.getByRole("button", {
      name: "ai_settings.profile_clear_learned",
    }) as HTMLButtonElement;
    expect(clearButton.disabled).toBe(true);
    const regenButton = screen.getByRole("button", {
      name: "ai_settings.profile_regenerate",
    }) as HTMLButtonElement;
    expect(regenButton.disabled).toBe(false);
  });

  it("点「重新生成」立即学习、回填画像并触发重判", async () => {
    renderSettings();
    await waitFor(() => screen.getByTestId("reading-profile-learned"));
    // 文案会随状态从「重新生成」变成「生成中…」，用当前可见的重新生成按钮触发
    fireEvent.click(
      screen.getByRole("button", { name: "ai_settings.profile_regenerate" }),
    );

    await waitFor(() => {
      expect(learnReadingProfile).toHaveBeenCalledTimes(1);
    });
    await waitFor(() => {
      expect(
        screen.getByTestId("reading-profile-learned").textContent,
      ).toContain("想看：\n- 独立游戏\n- 机械键盘\n不想看：\n- 营销广告");
      expect(rescoreDecisions).toHaveBeenCalledWith(200);
    });
  });

  it("已有画像时，清空经二次确认后调用清空接口并回到空态", async () => {
    renderSettings();
    await waitFor(() => screen.getByTestId("reading-profile-learned"));

    fireEvent.click(
      screen.getByRole("button", { name: "ai_settings.profile_clear_learned" }),
    );
    const confirmButtons = screen.getAllByText(
      "ai_settings.profile_clear_learned",
      { selector: "button" },
    );
    fireEvent.click(confirmButtons[confirmButtons.length - 1]!);

    await waitFor(() => {
      expect(clearReadingProfileLearned).toHaveBeenCalledTimes(1);
    });
    await waitFor(() => {
      expect(screen.getByText("ai_settings.profile_learned_empty")).toBeTruthy();
    });
  });

  it("重新生成失败时保留旧画像并显示错误", async () => {
    learnReadingProfile.mockRejectedValueOnce(new Error("model down"));
    renderSettings();
    await waitFor(() => screen.getByTestId("reading-profile-learned"));
    expect(
      screen.getByTestId("reading-profile-learned").textContent,
    ).toContain("想看：\n- 独立游戏\n不想看：\n- 营销广告");

    fireEvent.click(
      screen.getByRole("button", { name: "ai_settings.profile_regenerate" }),
    );

    await waitFor(() => {
      expect(screen.getByText("ai_settings.profile_learn_failed")).toBeTruthy();
    });
    expect(
      screen.getByTestId("reading-profile-learned").textContent,
    ).toContain("想看：\n- 独立游戏\n不想看：\n- 营销广告");
  });

  it("清空失败时保留旧画像并显示错误", async () => {
    clearReadingProfileLearned.mockRejectedValueOnce(new Error("boom"));
    renderSettings();
    await waitFor(() => screen.getByTestId("reading-profile-learned"));

    fireEvent.click(
      screen.getByRole("button", { name: "ai_settings.profile_clear_learned" }),
    );
    const confirmButtons = screen.getAllByText(
      "ai_settings.profile_clear_learned",
      { selector: "button" },
    );
    fireEvent.click(confirmButtons[confirmButtons.length - 1]!);

    await waitFor(() => {
      expect(screen.getByText("ai_settings.profile_clear_failed")).toBeTruthy();
    });
    expect(
      screen.getByTestId("reading-profile-learned").textContent,
    ).toContain("想看：\n- 独立游戏\n不想看：\n- 营销广告");
  });
});

describe("AISettings 翻译通道 / 文本朗读说明收进问号", () => {
  it("「免费翻译通道」标签旁挂问号，说明文字不再内联铺开", async () => {
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.translate_channel"));

    // 问号触发器就在标签元素内（桌面分支 role=button、aria-label 为 common.more_info）
    const label = screen.getByText("ai_settings.translate_channel");
    expect(
      within(label).getByRole("button", { name: "common.more_info" }),
    ).toBeTruthy();

    // 说明文案不作为内联文本直接展示（只由问号触发器承载）
    expect(screen.queryByText("ai_settings.translate_channel_hint")).toBeNull();
  });

  it("「免费翻译通道」触屏分支：点击问号后在 Popover 里展示说明", async () => {
    const originalMatchMedia = window.matchMedia;
    window.matchMedia = vi.fn().mockImplementation((query: string) => ({
      matches: query.includes("hover: none") || query.includes("pointer: coarse"),
      media: query,
      onchange: null,
      addEventListener: vi.fn(),
      removeEventListener: vi.fn(),
      addListener: vi.fn(),
      removeListener: vi.fn(),
      dispatchEvent: vi.fn(),
    })) as unknown as typeof window.matchMedia;
    try {
      renderSettings();
      await waitFor(() => screen.getByText("ai_settings.translate_channel"));

      const trigger = within(
        screen.getByText("ai_settings.translate_channel"),
      ).getByRole("button", { name: "common.more_info" });
      expect(screen.queryByText("ai_settings.translate_channel_hint")).toBeNull();
      fireEvent.click(trigger);
      await waitFor(() => {
        expect(
          screen.getByText("ai_settings.translate_channel_hint"),
        ).toBeTruthy();
      });
      // 关掉当前 Popover（模态弹层会把外部内容移出无障碍树）再验证下一个
      fireEvent.click(trigger);
      await waitFor(() => {
        expect(
          screen.queryByText("ai_settings.translate_channel_hint"),
        ).toBeNull();
      });

      // 「文本朗读」标题的问号点击后同样展示说明
      const ttsTrigger = within(
        screen.getByText("settings.tts_title"),
      ).getByRole("button", { name: "common.more_info" });
      expect(screen.queryByText("settings.tts_description")).toBeNull();
      fireEvent.click(ttsTrigger);
      await waitFor(() => {
        expect(screen.getByText("settings.tts_description")).toBeTruthy();
      });
    } finally {
      window.matchMedia = originalMatchMedia;
    }
  });

  it("「文本朗读」分区卡的说明收进标题旁问号，不再内联", async () => {
    renderSettings();
    await waitFor(() => screen.getByText("settings.tts_title"));

    const title = screen.getByText("settings.tts_title");
    expect(
      within(title).getByRole("button", { name: "common.more_info" }),
    ).toBeTruthy();
    expect(screen.queryByText("settings.tts_description")).toBeNull();
  });

  it("未启用免费通道时，空态提示仍保持内联展示", async () => {
    getAISettings.mockResolvedValueOnce({
      provider: "openai",
      apiKey: "",
      baseUrl: "",
      model: "gpt-4o-mini",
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
      providers: [],
      activeProviderId: "",
    });
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.translate_channel"));

    // 空态是状态提示，不收进问号，照常内联
    expect(
      screen.getByText("ai_settings.translate_channels_empty"),
    ).toBeTruthy();
    expect(screen.queryByText("ai_settings.translate_channel_hint")).toBeNull();
  });
});

const recommendSceneProviders = [
  {
    id: "chat",
    name: "DeepSeek",
    provider: "compatible" as const,
    baseUrl: "https://api.deepseek.com/v1",
    model: "deepseek-chat",
    apiKey: "sk-chat-masked",
  },
  {
    id: "ts",
    name: "TypeSafe",
    provider: "typesafe" as const,
    baseUrl: "https://api.typesafe.ai",
    model: "jev-latest",
    apiKey: "sk-ts-masked",
  },
];

function recommendSceneSettings(overrides: Record<string, unknown> = {}) {
  return {
    provider: "compatible",
    apiKey: "sk-chat-masked",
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
    providers: recommendSceneProviders,
    activeProviderId: "chat",
    ...overrides,
  };
}

async function openSelect(ariaLabel: string) {
  const trigger = screen.getByRole("button", { name: new RegExp(ariaLabel) });
  fireEvent.pointerDown(trigger, { pointerType: "mouse", button: 0 });
  fireEvent.mouseDown(trigger, { button: 0 });
  fireEvent.click(trigger);
  return trigger;
}

async function chooseOption(ariaLabel: string, optionName: string) {
  await openSelect(ariaLabel);
  const option = await screen.findByRole("option", { name: optionName });
  fireEvent.pointerDown(option, { pointerType: "mouse", button: 0 });
  fireEvent.pointerUp(option, { pointerType: "mouse", button: 0 });
  fireEvent.mouseDown(option, { button: 0 });
  fireEvent.mouseUp(option, { button: 0 });
  fireEvent.click(option);
}

describe("AISettings 推荐场景与生效提供商提示", () => {
  it("阅读画像卡片显示画像生成 / 阅读判定实际生效的提供商 · 模型，分场景行显示当前生效", async () => {
    getAISettings.mockResolvedValueOnce(
      recommendSceneSettings({
        sceneRecommendProfile: "provider:chat#deepseek-reasoner",
        sceneRecommendJudge: "provider:ts",
      }) as never,
    );
    renderSettings();
    await waitFor(() =>
      expect(screen.getByTestId("reading-profile-scenes")).toBeTruthy(),
    );
    expect(
      screen.getByTestId("reading-profile-generate-provider").textContent,
    ).toBe("DeepSeek · deepseek-reasoner");
    expect(
      screen.getByTestId("reading-profile-judge-provider").textContent,
    ).toBe("TypeSafe · jev-latest");
    expect(
      screen.getByText("ai_settings.scene_recommend_profile"),
    ).toBeTruthy();
    expect(screen.getByText("ai_settings.scene_recommend_judge")).toBeTruthy();
    expect(
      screen.getAllByText(
        "ai_settings.scene_effective:DeepSeek · deepseek-reasoner",
      ).length,
    ).toBeGreaterThan(0);
    expect(
      screen.getAllByText("ai_settings.scene_effective:TypeSafe · jev-latest")
        .length,
    ).toBeGreaterThan(0);
  });

  it("未配置时画像生成 / 阅读判定分别提示不会生成画像、不会判定；点「去设置场景」滚动到分场景模型", async () => {
    const scrollIntoView = vi.fn();
    const original = Element.prototype.scrollIntoView;
    Object.defineProperty(Element.prototype, "scrollIntoView", {
      configurable: true,
      value: scrollIntoView,
    });
    try {
      getAISettings.mockResolvedValueOnce({
        provider: "openai",
        apiKey: "",
        baseUrl: "",
        model: "gpt-4o-mini",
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
        providers: [],
        activeProviderId: "",
      });
      renderSettings();
      await waitFor(() =>
        expect(screen.getByTestId("reading-profile-scenes")).toBeTruthy(),
      );
      expect(
        screen.getByTestId("reading-profile-generate-provider").textContent,
      ).toBe("ai_settings.profile_effective_generate_unset");
      expect(
        screen.getByTestId("reading-profile-judge-provider").textContent,
      ).toBe("ai_settings.profile_effective_judge_unset");
      fireEvent.click(screen.getByTestId("reading-profile-go-scenes"));
      expect(scrollIntoView).toHaveBeenCalledTimes(1);
    } finally {
      Object.defineProperty(Element.prototype, "scrollIntoView", {
        configurable: true,
        value: original,
      });
    }
  });

  it("推荐 · 画像生成下拉只列普通模型（不含 TypeSafe）", async () => {
    getAISettings.mockResolvedValueOnce(recommendSceneSettings() as never);
    renderSettings();
    await waitFor(() =>
      expect(screen.getByText("ai_settings.scene_recommend_profile")).toBeTruthy(),
    );
    await openSelect("ai_settings.scene_recommend_profile");
    expect(
      await screen.findByRole("option", { name: "DeepSeek · deepseek-chat" }),
    ).toBeTruthy();
    expect(
      screen.getByRole("option", { name: "ai_settings.scene_follow" }),
    ).toBeTruthy();
    expect(screen.queryByRole("option", { name: "TypeSafe · jev-latest" })).toBeNull();
  });

  it("阅读判定指向已删除的提供商：卡片提示不会判定，下拉标签显示不会判定", async () => {
    getAISettings.mockResolvedValueOnce(
      recommendSceneSettings({ sceneRecommendJudge: "provider:gone" }) as never,
    );
    renderSettings();
    await waitFor(() =>
      expect(
        screen.getByTestId("reading-profile-judge-provider").textContent,
      ).toBe("ai_settings.profile_effective_judge_unset"),
    );
    await openSelect("ai_settings.scene_recommend_judge");
    expect(
      await screen.findByRole("option", {
        name: "ai_settings.scene_provider_gone_judge",
      }),
    ).toBeTruthy();
  });

  it("质量打分行的长说明仍走问号，行内只显示当前生效", async () => {
    getAISettings.mockResolvedValueOnce(
      recommendSceneSettings({ sceneQuality: "provider:ts" }) as never,
    );
    renderSettings();
    await waitFor(() =>
      expect(screen.getByText("ai_settings.scene_quality")).toBeTruthy(),
    );
    const label = screen.getByText("ai_settings.scene_quality");
    const rowText = label.parentElement?.textContent ?? "";
    expect(rowText).toContain(
      "ai_settings.scene_effective:TypeSafe · jev-latest",
    );
    expect(rowText).not.toContain("ai_settings.scene_quality_hint");
    expect(
      within(label.parentElement as HTMLElement).getByLabelText(
        "common.more_info",
      ),
    ).toBeTruthy();
  });

  it("推荐 · 阅读判定下拉只列 TypeSafe 与「不配置（不判定）」", async () => {
    getAISettings.mockResolvedValueOnce(recommendSceneSettings() as never);
    renderSettings();
    await waitFor(() =>
      expect(screen.getByText("ai_settings.scene_recommend_judge")).toBeTruthy(),
    );
    await openSelect("ai_settings.scene_recommend_judge");
    expect(
      await screen.findByRole("option", { name: "TypeSafe · jev-latest" }),
    ).toBeTruthy();
    expect(
      screen.getByRole("option", { name: "ai_settings.scene_judge_unset" }),
    ).toBeTruthy();
    expect(
      screen.queryByRole("option", { name: "DeepSeek · deepseek-chat" }),
    ).toBeNull();
  });

  it("翻译下拉可选用只用免费翻译通道", async () => {
    getAISettings.mockResolvedValueOnce(recommendSceneSettings() as never);
    renderSettings();
    await waitFor(() =>
      expect(screen.getByText("ai_settings.scene_translate")).toBeTruthy(),
    );
    await openSelect("ai_settings.scene_translate");
    expect(
      await screen.findByRole("option", {
        name: "ai_settings.scene_translate_free",
      }),
    ).toBeTruthy();
  });

  it("摘要下拉提供只用免费与只用本地规则，且未配模型时也可打开", async () => {
    getAISettings.mockResolvedValueOnce({
      provider: "openai",
      apiKey: "",
      baseUrl: "",
      model: "",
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
      providers: [],
      activeProviderId: "",
    });
    renderSettings();
    await waitFor(() =>
      expect(screen.getByText("ai_settings.scene_summary")).toBeTruthy(),
    );
    await openSelect("ai_settings.scene_summary");
    expect(
      await screen.findByRole("option", {
        name: "ai_settings.scene_summary_free",
      }),
    ).toBeTruthy();
    expect(
      screen.getByRole("option", { name: "ai_settings.scene_summary_local" }),
    ).toBeTruthy();
  });

  it("翻译选只用免费：自动保存 sceneTranslate=free 并禁用模型回落", async () => {
    getAISettings.mockResolvedValueOnce(
      recommendSceneSettings({ translateChannels: ["google"] }) as never,
    );
    updateAISettings.mockImplementationOnce(async (payload) => payload);
    renderSettings();
    await waitFor(() =>
      expect(screen.getByText("ai_settings.scene_translate")).toBeTruthy(),
    );

    await chooseOption(
      "ai_settings.scene_translate",
      "ai_settings.scene_translate_free",
    );

    await waitFor(
      () => {
        expect(updateAISettings).toHaveBeenCalledTimes(1);
      },
      { timeout: 2500 },
    );
    const payload = updateAISettings.mock.calls[0]?.[0] ?? {};
    expect(payload.sceneTranslate).toBe("free");

    await waitFor(() => {
      const label = screen.getByText("ai_settings.fallback_to_model");
      const row = label.closest('[aria-disabled="true"]');
      expect(row).toBeTruthy();
      expect(
        within(row as HTMLElement).getByRole("switch"),
      ).toHaveProperty("disabled", true);
    });
    expect(
      screen.getAllByText(
        "ai_settings.scene_effective:ai_settings.scene_translate_free",
      ).length,
    ).toBeGreaterThan(0);
  });

  it("无模型时摘要选只用本地规则：保存 sceneSummary=local 并显示生效文案", async () => {
    getAISettings.mockResolvedValueOnce({
      provider: "openai",
      apiKey: "",
      baseUrl: "",
      model: "",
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
      providers: [],
      activeProviderId: "",
    });
    updateAISettings.mockImplementationOnce(async (payload) => payload);
    renderSettings();
    await waitFor(() =>
      expect(screen.getByText("ai_settings.scene_summary")).toBeTruthy(),
    );

    await chooseOption(
      "ai_settings.scene_summary",
      "ai_settings.scene_summary_local",
    );

    await waitFor(
      () => {
        expect(updateAISettings).toHaveBeenCalledTimes(1);
      },
      { timeout: 2500 },
    );
    const payload = updateAISettings.mock.calls[0]?.[0] ?? {};
    expect(payload.sceneSummary).toBe("local");
    await waitFor(() => {
      expect(
        screen.getAllByText(
          "ai_settings.scene_effective:ai_settings.scene_summary_local",
        ).length,
      ).toBeGreaterThan(0);
    });
  });

  it("无免费通道时摘要选只用免费：保存成功并提示生效文案退回本地规则", async () => {
    getAISettings.mockResolvedValueOnce({
      provider: "openai",
      apiKey: "",
      baseUrl: "",
      model: "",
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
      providers: [],
      activeProviderId: "",
    });
    updateAISettings.mockImplementationOnce(async (payload) => payload);
    renderSettings();
    await waitFor(() =>
      expect(screen.getByText("ai_settings.scene_summary")).toBeTruthy(),
    );

    await chooseOption(
      "ai_settings.scene_summary",
      "ai_settings.scene_summary_free",
    );

    await waitFor(
      () => {
        expect(updateAISettings).toHaveBeenCalledTimes(1);
      },
      { timeout: 2500 },
    );
    const payload = updateAISettings.mock.calls[0]?.[0] ?? {};
    expect(payload.sceneSummary).toBe("free");
    await waitFor(() => {
      expect(
        screen.getAllByText(
          "ai_settings.scene_effective:ai_settings.scene_summary_free_unavailable",
        ).length,
      ).toBeGreaterThan(0);
    });
  });

  it("翻译选只用免费但未启用任何免费通道：空通道与生效提示都换成不可用说明", async () => {
    getAISettings.mockResolvedValueOnce(
      recommendSceneSettings({
        sceneTranslate: "free",
        translateChannels: [],
        translateChannel: "",
      }) as never,
    );
    renderSettings();
    await waitFor(() =>
      expect(screen.getByText("ai_settings.translate_channels_empty_free")).toBeTruthy(),
    );
    expect(
      screen.getAllByText(
        "ai_settings.scene_effective:ai_settings.scene_translate_free_unavailable",
      ).length,
    ).toBeGreaterThan(0);
  });

});
