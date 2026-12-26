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

/** 切到「行为」子标签并等待核心行出现 */
async function gotoBehavior() {
  fireEvent.click(screen.getByRole("tab", { name: "ai_settings.tab_behavior" }));
  await waitFor(() =>
    expect(screen.getByText("ai_settings.summary_language")).toBeTruthy(),
  );
}

/** 切到「模型」子标签 */
async function gotoModels() {
  fireEvent.click(screen.getByRole("tab", { name: "ai_settings.tab_models" }));
  await waitFor(() =>
    expect(screen.getByText("ai_settings.providers")).toBeTruthy(),
  );
}

/** 展开指定折叠卡 */
function expandCollapsible(testId: string) {
  fireEvent.click(
    screen.getByTestId(testId).querySelector("button")!,
  );
}

/** 按标签文字找到整行 SettingRow（标签与控件是兄弟节点） */
function rowWithLabel(label: string): HTMLElement {
  let node: Element | null = screen.getByText(label);
  while (node && !(node instanceof HTMLElement && node.className.includes("justify-between"))) {
    node = node.parentElement;
  }
  return node!;
}

function collapsibleExpanded(testId: string) {
  return screen
    .getByTestId(testId)
    .querySelector("button")!
    .getAttribute("aria-expanded");
}

describe("AI 子标签结构", () => {
  it("默认「模型」：展示提供商 + 分场景模型，行为核心行不可见", async () => {
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));

    expect(screen.getByText("ai_settings.scene_section")).toBeTruthy();
    expect(screen.queryByText("ai_settings.summary_language")).toBeNull();

    // 四个折叠卡都在行为页，模型页不出现
    expect(screen.queryByText("ai_settings.behavior_advanced")).toBeNull();
    expect(screen.queryByText("ai_settings.profile_section")).toBeNull();
  });

  it("切「行为」：摘要 / 翻译两组共 5 行可见，四个折叠头默认收起", async () => {
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();

    expect(screen.getByText("ai_settings.behavior_section")).toBeTruthy();
    expect(screen.getByText("ai_settings.behavior_group_summary")).toBeTruthy();
    expect(screen.getByText("ai_settings.behavior_group_translate")).toBeTruthy();

    [
      "ai_settings.summary_language",
      "ai_settings.translate_channel",
      "ai_settings.auto_translate",
      "ai_settings.auto_summary",
      "ai_settings.entry_brief",
    ].forEach((label) =>
      expect(screen.getByText(label)).toBeTruthy(),
    );

    // 四个折叠头标题
    expect(screen.getByText("ai_settings.behavior_advanced")).toBeTruthy();
    expect(screen.getByText("settings.tts_title")).toBeTruthy();
    expect(screen.getByText("ai_settings.profile_section")).toBeTruthy();
    expect(screen.getByText("ai_settings.quality_preview_title")).toBeTruthy();

    // 高级选项内的控件未展开前不可见
    expect(screen.queryByText("ai_settings.fallback_to_model")).toBeNull();

    expect(collapsibleExpanded("ai-advanced-collapsible")).toBe("false");
    expect(collapsibleExpanded("ai-speech-collapsible")).toBe("false");
    expect(collapsibleExpanded("ai-profile-collapsible")).toBe("false");
    expect(collapsibleExpanded("ai-quality-collapsible")).toBe("false");

    // 折叠卡顺序按草图 B：高级选项 → 文本朗读 → 阅读画像 → 质量打分预览
    const order = [
      "ai-advanced-collapsible",
      "ai-speech-collapsible",
      "ai-profile-collapsible",
      "ai-quality-collapsible",
    ].map((testId) => screen.getByTestId(testId));
    for (let i = 0; i < order.length - 1; i++) {
      const current = order[i];
      const next = order[i + 1];
      if (!current || !next) throw new Error("折叠卡缺失");
      expect(
        current.compareDocumentPosition(next) &
          Node.DOCUMENT_POSITION_FOLLOWING,
      ).toBeTruthy();
    }
  });

  it("展开高级选项可见原有 4 项控件", async () => {
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();

    expandCollapsible("ai-advanced-collapsible");
    expect(collapsibleExpanded("ai-advanced-collapsible")).toBe("true");
    expect(screen.getByText("ai_settings.fallback_to_model")).toBeTruthy();
    expect(screen.getByText("ai_settings.ai_use_proxy")).toBeTruthy();
    expect(
      screen.getByText("ai_settings.quality_rescore_on_full_text"),
    ).toBeTruthy();
    expect(screen.getByText("ai_settings.rate_limit_label")).toBeTruthy();
  });

  it("往返切换子标签保留未保存的行为改动", async () => {
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();

    const autoTranslateRow = rowWithLabel("ai_settings.auto_translate");
    const toggle = autoTranslateRow.querySelector('[role="switch"]')!;
    expect(toggle.getAttribute("data-state")).toBe("unchecked");

    fireEvent.click(toggle);
    expect(toggle.getAttribute("data-state")).toBe("checked");

    // 切到模型再切回行为：改动不能丢
    await gotoModels();
    await gotoBehavior();
    const toggleBack = rowWithLabel("ai_settings.auto_translate").querySelector(
      '[role="switch"]',
    )!;
    expect(toggleBack.getAttribute("data-state")).toBe("checked");
  });

  it("往返切换子标签保留未保存的提供商草稿", async () => {
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));

    // 打开内联新建提供商表单
    fireEvent.click(
      screen.getByRole("button", { name: "ai_settings.add_provider" }),
    );
    await waitFor(() =>
      expect(screen.getByText("ai_settings.creating_badge")).toBeTruthy(),
    );

    await gotoBehavior();
    await gotoModels();

    // 草稿表单仍在，未因子标签切换被卸载重置
    expect(screen.getByText("ai_settings.creating_badge")).toBeTruthy();
  });
});

describe("AISettings 自动阅读画像卡片", () => {
  async function openProfile() {
    const view = renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();
    expandCollapsible("ai-profile-collapsible");
    return view;
  }

  it("只读展示自动画像 learned；不渲染手写 textarea / 保存 / 重新判定按钮", async () => {
    const { container } = await openProfile();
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
    await openProfile();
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
    await openProfile();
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
    await openProfile();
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
    await openProfile();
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
    await openProfile();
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

describe("AISettings 质量打分预览折叠卡", () => {
  it("展开后可见打分按钮与历史记录区", async () => {
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();

    expandCollapsible("ai-quality-collapsible");
    expect(collapsibleExpanded("ai-quality-collapsible")).toBe("true");
    expect(
      screen.getByRole("button", { name: "ai_settings.quality_score_recent" }),
    ).toBeTruthy();
  });
});

describe("AISettings 行为分组与主树样式翻译通道", () => {
  it("「AI 行为」卡片里摘要组的行全部在翻译组之前", async () => {
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();

    const summaryGroup = screen.getByText("ai_settings.behavior_group_summary");
    const translateGroup = screen.getByText("ai_settings.behavior_group_translate");
    for (const key of [
      "ai_settings.summary_language",
      "ai_settings.auto_summary",
      "ai_settings.entry_brief",
    ]) {
      const row = screen.getByText(key);
      expect(
        summaryGroup.compareDocumentPosition(row) &
          Node.DOCUMENT_POSITION_FOLLOWING,
      ).toBeTruthy();
      expect(
        row.compareDocumentPosition(translateGroup) &
          Node.DOCUMENT_POSITION_FOLLOWING,
      ).toBeTruthy();
    }
    for (const key of [
      "ai_settings.translate_channel",
      "ai_settings.auto_translate",
    ]) {
      const row = screen.getByText(key);
      expect(
        translateGroup.compareDocumentPosition(row) &
          Node.DOCUMENT_POSITION_FOLLOWING,
      ).toBeTruthy();
    }
  });

  it("「免费翻译通道」直接展开在主树样式卡片里，说明只走问号不内联", async () => {
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();

    expect(screen.queryByTestId("ai-translate-collapsible")).toBeNull();
    const channelLabel = screen.getByText("ai_settings.translate_channel");
    // 标题旁的问号按钮承载说明；不内联 hint 文本
    expect(
      channelLabel.querySelector('[aria-label="common.more_info"]'),
    ).toBeTruthy();
    expect(screen.queryByText("ai_settings.translate_channel_hint")).toBeNull();
    // 当前已选通道 + 移除按钮直接可见；上下箭头已移除，条目整行可拖动排序
    const channelItem = screen.getByText("ai_settings.translate_channel_google");
    expect(channelItem).toBeTruthy();
    expect(
      screen.queryAllByTitle("ai_settings.translate_channel_up"),
    ).toHaveLength(0);
    expect(
      screen.queryAllByTitle("ai_settings.translate_channel_down"),
    ).toHaveLength(0);
    const dragItem = channelItem.closest("li");
    expect(dragItem).toBeTruthy();
    expect(dragItem!.className).toContain("cursor-grab");
    expect(dragItem!.className).toContain("select-none");
    expect(screen.getAllByTitle("ai_settings.translate_channel_remove")).toHaveLength(1);
    // 旧「管理通道」入口已移除
    expect(screen.queryByText("ai_settings.translate_channel_manage")).toBeNull();
  });

  it("「文本朗读」折叠卡展开后标题可见，说明不内联", async () => {
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();

    expandCollapsible("ai-speech-collapsible");
    await waitFor(() => screen.getByText("settings.tts_title"));
    expect(screen.queryByText("settings.tts_description")).toBeNull();
  });

  it("未启用免费通道时直接显示空态与未选通道添加按钮", async () => {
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
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();

    expect(screen.getByText("ai_settings.translate_channels_empty")).toBeTruthy();
    expect(screen.queryByText("ai_settings.translate_channel_hint")).toBeNull();
    // 未选通道全部以添加按钮形式出现
    for (const key of [
      "ai_settings.translate_channel_google",
      "ai_settings.translate_channel_youdao",
      "ai_settings.translate_channel_microsoft",
      "ai_settings.translate_channel_bilibili",
    ]) {
      expect(screen.getByText(key)).toBeTruthy();
    }
  });

  it("翻译通道列表整行直接拖动排序并保留删除按钮，上下箭头已移除", async () => {
    getAISettings.mockResolvedValueOnce({
      provider: "openai",
      apiKey: "",
      baseUrl: "",
      model: "gpt-4o-mini",
      requestOptions: {},
      summaryLanguage: "zh-CN",
      translateChannel: "google",
      translateChannels: ["google", "youdao"],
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
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();

    const googleNode = screen.getByText("ai_settings.translate_channel_google");
    const youdaoNode = screen.getByText("ai_settings.translate_channel_youdao");
    expect(googleNode).toBeTruthy();
    expect(youdaoNode).toBeTruthy();
    // 上下箭头与独立拖拽手柄按钮都不再存在
    expect(
      screen.queryAllByTitle("ai_settings.translate_channel_up"),
    ).toHaveLength(0);
    expect(
      screen.queryAllByTitle("ai_settings.translate_channel_down"),
    ).toHaveLength(0);
    expect(
      screen.queryByRole("button", { name: "ai_settings.translate_channel_drag" }),
    ).toBeNull();
    expect(
      screen.getAllByTitle("ai_settings.translate_channel_remove"),
    ).toHaveLength(2);
    // 整条通道项本身是可拖动项（不是只靠手柄），带抓取光标与禁选文本
    const googleItem = googleNode.closest("li")!;
    const youdaoItem = youdaoNode.closest("li")!;
    expect(googleItem.className).toContain("cursor-grab");
    expect(googleItem.className).toContain("select-none");
    expect(youdaoItem.className).toContain("cursor-grab");
    // 未选通道保留添加按钮
    expect(screen.getByText("ai_settings.translate_channel_microsoft")).toBeTruthy();
    expect(screen.getByText("ai_settings.translate_channel_bilibili")).toBeTruthy();

    // 点第一条的删除按钮：列表里只剩一条（Google 会回到下方添加按钮，因此用剩余删除按钮数判断）
    fireEvent.click(
      within(googleItem).getByTitle("ai_settings.translate_channel_remove"),
    );
    expect(
      screen.getAllByTitle("ai_settings.translate_channel_remove"),
    ).toHaveLength(1);
    // 卸载以清掉行为区 800ms 防抖自动保存定时器，避免使用默认空返回 mock 时抛错
    cleanup();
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
      expect(
        screen.getByText("ai_settings.scene_recommend_profile"),
      ).toBeTruthy(),
    );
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

    await gotoBehavior();
    expandCollapsible("ai-profile-collapsible");
    await waitFor(() =>
      expect(screen.getByTestId("reading-profile-scenes")).toBeTruthy(),
    );
    expect(
      screen.getByTestId("reading-profile-generate-provider").textContent,
    ).toBe("DeepSeek · deepseek-reasoner");
    expect(
      screen.getByTestId("reading-profile-judge-provider").textContent,
    ).toBe("TypeSafe · jev-latest");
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
        expect(screen.getByText("ai_settings.scene_recommend_profile")).toBeTruthy(),
      );
      await gotoBehavior();
      expandCollapsible("ai-profile-collapsible");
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
      await waitFor(() => expect(scrollIntoView).toHaveBeenCalledTimes(1));
      expect(screen.getByText("ai_settings.scene_section")).toBeTruthy();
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
      expect(screen.getByText("ai_settings.scene_recommend_judge")).toBeTruthy(),
    );
    await gotoBehavior();
    expandCollapsible("ai-profile-collapsible");
    await waitFor(() =>
      expect(
        screen.getByTestId("reading-profile-judge-provider").textContent,
      ).toBe("ai_settings.profile_effective_judge_unset"),
    );
    await gotoModels();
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

    expect(
      screen.getAllByText(
        "ai_settings.scene_effective:ai_settings.scene_translate_free",
      ).length,
    ).toBeGreaterThan(0);

    await gotoBehavior();
    expandCollapsible("ai-advanced-collapsible");
    await waitFor(() => {
      const label = screen.getByText("ai_settings.fallback_to_model");
      const row = label.closest('[aria-disabled="true"]');
      expect(row).toBeTruthy();
      expect(
        within(row as HTMLElement).getByRole("switch"),
      ).toHaveProperty("disabled", true);
    });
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
      expect(
        screen.getAllByText(
          "ai_settings.scene_effective:ai_settings.scene_translate_free_unavailable",
        ).length,
      ).toBeGreaterThan(0),
    );
    await gotoBehavior();
    await waitFor(() =>
      expect(screen.getByText("ai_settings.translate_channels_empty_free")).toBeTruthy(),
    );
  });

});
