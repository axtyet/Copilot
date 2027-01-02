import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, cleanup, fireEvent, waitFor, screen, within } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";

import { AISettings } from "./AISettings";
import { getDirtySettings } from "@/stores/settings-dirty-store";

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
  getAISettings,
  updateAISettings,
  testAIConnection,
  listAIModels,
  getEmbeddingStatus,
  rebuildEmbeddingIndex,
  backfillEmbeddingIndex,
  fetchProviders,
} = vi.hoisted(() => ({
  getAISettings: vi.fn(async () => ({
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
  })),
  updateAISettings: vi.fn(async (_payload: Record<string, unknown>) => ({}) as Record<string, unknown>),
  testAIConnection: vi.fn(async () => ({ success: true, message: "ok" })),
  listAIModels: vi.fn(async () => []),
  getEmbeddingStatus: vi.fn(async () => ({
    configured: false,
    ready: false,
    dim: 0,
    embedded: 0,
    failed: 0,
    pending: 0,
    limitReached: false,
    needsRebuild: false,
    running: false,
    scopeDays: 90,
    maxEntries: 20000,
    batchSize: 10,
    textChars: 3000,
    queryPrefix: "",
    docPrefix: "",
    minSimilarity: 0.3,
  })),
  rebuildEmbeddingIndex: vi.fn(async () => ({ queued: 0, dim: 0, model: "" })),
  backfillEmbeddingIndex: vi.fn(async () => ({ queued: 0 })),
  fetchProviders: vi.fn(async () => []),
}));

vi.mock("@/api", () => ({
  ApiError: class extends Error {},
  getAISettings,
  updateAISettings,
  testAIConnection,
  listAIModels,
  getEmbeddingStatus,
  rebuildEmbeddingIndex,
  backfillEmbeddingIndex,
}));

vi.mock("@/plugins/api", () => ({
  fetchProviders: fetchProviders,
}))

function renderSettings() {
  return render(
    <QueryClientProvider client={new QueryClient()}>
      <AISettings />
    </QueryClientProvider>,
  );
}

beforeEach(() => {
  cleanup();
  getAISettings.mockClear();
  updateAISettings.mockClear();
  fetchProviders.mockClear().mockResolvedValue([]);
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

  it("切「行为」：摘要 / 翻译两组共 5 行可见，高级选项与朗读两个折叠头默认收起", async () => {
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

    // 折叠头标题：阅读画像 / 质量打分预览 / 全文重打分已迁到推荐页
    expect(screen.getByText("ai_settings.behavior_advanced")).toBeTruthy();
    expect(screen.getByText("settings.tts_title")).toBeTruthy();
    expect(screen.queryByText("ai_settings.profile_section")).toBeNull();
    expect(screen.queryByText("recommend_settings.quality_preview_title")).toBeNull();

    // 高级选项内的控件未展开前不可见
    expect(screen.queryByText("ai_settings.fallback_to_model")).toBeNull();

    expect(collapsibleExpanded("ai-advanced-collapsible")).toBe("false");
    expect(collapsibleExpanded("ai-speech-collapsible")).toBe("false");

    // 折叠卡顺序：高级 → 文本朗读
    const order = [
      "ai-advanced-collapsible",
      "ai-speech-collapsible",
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

  it("展开高级选项可见 3 项控件，不含全文后重打分", async () => {
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();

    expandCollapsible("ai-advanced-collapsible");
    expect(collapsibleExpanded("ai-advanced-collapsible")).toBe("true");
    expect(screen.getByText("ai_settings.fallback_to_model")).toBeTruthy();
    expect(screen.getByText("ai_settings.ai_use_proxy")).toBeTruthy();
    expect(screen.queryByText("ai_settings.quality_rescore_on_full_text")).toBeNull();
    expect(screen.getByText("ai_settings.rate_limit_label")).toBeTruthy();
  });

  it("AI 页不再出现阅读画像 / 质量打分 / 全文重打分入口", async () => {
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();

    expect(screen.queryByText("ai_settings.profile_section")).toBeNull();
    expect(screen.queryByText("recommend_settings.profile_section")).toBeNull();
    expect(screen.queryByText("recommend_settings.quality_preview_title")).toBeNull();
    expect(screen.queryByText("ai_settings.quality_rescore_on_full_text")).toBeNull();
    expect(screen.queryByText("recommend_settings.quality_rescore_on_full_text")).toBeNull();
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

  it("添加提供商走两步行内编辑：先填连接信息，再挑模型并保存", async () => {
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));

    fireEvent.click(
      screen.getByRole("button", { name: "ai_settings.add_provider" }),
    );
    await waitFor(() =>
      expect(screen.getByTestId("provider-editor-panel")).toBeTruthy(),
    );
    // 行内展开，不弹 Modal
    expect(screen.queryByRole("dialog")).toBeNull();

    // 第一步：Base URL 未填时不能进入下一步
    const nextButton = screen.getByRole("button", {
      name: "ai_settings.provider_modal_next",
    }) as HTMLButtonElement;
    expect(nextButton.disabled).toBe(true);

    fireEvent.change(
      screen.getByPlaceholderText("https://openrouter.ai/api/v1"),
      { target: { value: "https://api.example.com/v1" } },
    );
    expect(nextButton.disabled).toBe(false);
    fireEvent.click(nextButton);

    // 第二步：手动补一个模型，成为默认模型后保存并设为当前
    await waitFor(() =>
      expect(screen.getByText("ai_settings.models_library")).toBeTruthy(),
    );
    const saveButton = screen.getByRole("button", {
      name: "ai_settings.save_and_activate",
    }) as HTMLButtonElement;
    // 模型库为空时不能保存，避免把空的当前提供商落库
    expect(saveButton.disabled).toBe(true);
    fireEvent.change(
      screen.getByRole("textbox", { name: "ai_settings.add_model" }),
      { target: { value: "gpt-4o" } },
    );
    fireEvent.click(
      screen.getByRole("button", { name: "ai_settings.add_model" }),
    );
    expect(screen.getByTestId("provider-model-gpt-4o")).toBeTruthy();
    expect(saveButton.disabled).toBe(false);

    updateAISettings.mockResolvedValueOnce(await getAISettings());
    fireEvent.click(saveButton);
    await waitFor(() => expect(updateAISettings).toHaveBeenCalled());
    const payload = updateAISettings.mock.calls.at(-1)?.[0] as Record<
      string,
      unknown
    >;
    const savedProviders = payload.providers as Array<
      Record<string, unknown>
    >;
    expect(savedProviders[0]?.model).toBe("gpt-4o");
    expect((payload.providers as unknown[]).length).toBe(1);
    await waitFor(() =>
      expect(screen.queryByTestId("provider-editor-panel")).toBeNull(),
    );
  });

  it("提供商列表展示名称、协议、模型与当前标记，点编辑在行内展开编辑区", async () => {
    getAISettings.mockResolvedValueOnce({
      provider: "openai",
      apiKey: "sk-test",
      baseUrl: "https://api.openai.com/v1",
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
      activeProviderId: "p1",
      providers: [
        {
          id: "p1",
          provider: "openai",
          name: "主力",
          apiKey: "sk-test",
          baseUrl: "https://api.openai.com/v1",
          model: "gpt-4o-mini",
          models: ["gpt-4o-mini", "gpt-4o"],
        },
      ],
    } as never);
    renderSettings();
    await waitFor(() => expect(screen.getByTestId("provider-item-p1")).toBeTruthy());
    const row = screen.getByTestId("provider-item-p1");
    expect(within(row).getByText("主力")).toBeTruthy();
    expect(within(row).getByText("ai_settings.active_badge")).toBeTruthy();
    expect(within(row).getByText("api.openai.com")).toBeTruthy();
    expect(within(row).getByText("ai_settings.provider_openai")).toBeTruthy();

    fireEvent.click(within(row).getByRole("button", { name: "actions.edit" }));
    await waitFor(() =>
      expect(screen.getByTestId("provider-editor-panel")).toBeTruthy(),
    );
    expect(
      (
        screen.getByPlaceholderText(
          "ai_settings.provider_name_placeholder",
        ) as HTMLInputElement
      ).value,
    ).toBe("主力");
  });
  it("编辑有未保存改动时，点别的行或新建都不切换，并提示先保存或取消", async () => {
    getAISettings.mockResolvedValueOnce({
      provider: "openai",
      apiKey: "sk-a",
      baseUrl: "https://api.openai.com/v1",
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
      activeProviderId: "p1",
      providers: [
        {
          id: "p1",
          provider: "openai",
          name: "主力",
          apiKey: "sk-a",
          baseUrl: "https://api.openai.com/v1",
          model: "gpt-4o-mini",
          models: ["gpt-4o-mini"],
        },
        {
          id: "p2",
          provider: "compatible",
          name: "备用",
          apiKey: "sk-b",
          baseUrl: "https://openrouter.ai/api/v1",
          model: "deepseek-chat",
          models: ["deepseek-chat"],
        },
      ],
    } as never);
    renderSettings();
    await waitFor(() => expect(screen.getByTestId("provider-item-p1")).toBeTruthy());

    const row1 = screen.getByTestId("provider-item-p1");
    const row2 = screen.getByTestId("provider-item-p2");
    fireEvent.click(within(row1).getByRole("button", { name: "actions.edit" }));
    await waitFor(() =>
      expect(screen.getByTestId("provider-editor-panel")).toBeTruthy(),
    );

    fireEvent.change(
      screen.getByPlaceholderText("ai_settings.provider_name_placeholder"),
      { target: { value: "主力改" } },
    );
    // 已有未保存改动：点另一行不切换
    fireEvent.click(within(row2).getAllByRole("button")[0]!);
    expect(screen.getByTestId("provider-item-p1").getAttribute("data-editing")).toBe("true");
    expect(screen.getByTestId("provider-item-p2").getAttribute("data-editing")).toBe("false");
    expect(screen.getAllByText("ai_settings.draft_unsaved_switch_hint").length).toBeGreaterThan(0);

    // 点新建也不切换
    fireEvent.click(
      screen.getByRole("button", { name: "ai_settings.add_provider" }),
    );
    expect(screen.getByTestId("provider-item-p1").getAttribute("data-editing")).toBe("true");
    expect(
      (
        screen.getByPlaceholderText(
          "ai_settings.provider_name_placeholder",
        ) as HTMLInputElement
      ).value,
    ).toBe("主力改");

    // 取消丢弃改动后，可切到另一行
    fireEvent.click(screen.getByRole("button", { name: "ai_settings.collapse_editor" }));
    await waitFor(() =>
      expect(screen.queryByTestId("provider-editor-panel")).toBeNull(),
    );
    fireEvent.click(within(row2).getAllByRole("button")[0]!);
    await waitFor(() =>
      expect(screen.getByTestId("provider-item-p2").getAttribute("data-editing")).toBe("true"),
    );
    expect(
      (
        screen.getByPlaceholderText(
          "ai_settings.provider_name_placeholder",
        ) as HTMLInputElement
      ).value,
    ).toBe("备用");
  });

  it("删除提供商先在行内二次确认，确认后移除并把当前使用切到剩余可用提供商", async () => {
    getAISettings.mockResolvedValueOnce({
      provider: "openai",
      apiKey: "sk-a",
      baseUrl: "https://api.openai.com/v1",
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
      activeProviderId: "p1",
      providers: [
        {
          id: "p1",
          provider: "openai",
          name: "主力",
          apiKey: "sk-a",
          baseUrl: "https://api.openai.com/v1",
          model: "gpt-4o-mini",
          models: ["gpt-4o-mini"],
        },
        {
          id: "p2",
          provider: "compatible",
          name: "备用",
          apiKey: "sk-b",
          baseUrl: "https://openrouter.ai/api/v1",
          model: "deepseek-chat",
          models: ["deepseek-chat"],
        },
      ],
    } as never);
    renderSettings();
    await waitFor(() => expect(screen.getByTestId("provider-item-p1")).toBeTruthy());

    // 点垃圾桶只在行内展开确认条；取消不落库
    fireEvent.click(screen.getByTestId("provider-delete-p1"));
    const confirm = await screen.findByTestId("provider-delete-confirm-p1");
    expect(screen.queryByRole("alertdialog")).toBeNull();
    expect(within(confirm).getByText("ai_settings.delete_provider_title")).toBeTruthy();
    expect(
      within(confirm).getByText("ai_settings.delete_provider_active_hint"),
    ).toBeTruthy();
    fireEvent.click(within(confirm).getByRole("button", { name: "actions.cancel" }));
    expect(updateAISettings).not.toHaveBeenCalled();
    expect(screen.queryByTestId("provider-delete-confirm-p1")).toBeNull();
    expect(screen.getByTestId("provider-item-p1")).toBeTruthy();

    // 确认删除：p1 被移除，当前使用切到 p2
    fireEvent.click(screen.getByTestId("provider-delete-p1"));
    const confirmAgain = await screen.findByTestId("provider-delete-confirm-p1");
    updateAISettings.mockResolvedValueOnce(await getAISettings());
    fireEvent.click(
      within(confirmAgain).getByRole("button", {
        name: "ai_settings.delete_provider",
      }),
    );
    await waitFor(() => expect(updateAISettings).toHaveBeenCalled());
    const payload = updateAISettings.mock.calls.at(-1)?.[0] as Record<
      string,
      unknown
    >;
    expect((payload.providers as Array<Record<string, unknown>>).map((p) => p.id)).toEqual([
      "p2",
    ]);
    expect(payload.activeProviderId).toBe("p2");
    expect(payload.model).toBe("deepseek-chat");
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

  it("「翻译通道」直接展开在主树样式卡片里，说明只走问号不内联", async () => {
    fetchProviders.mockResolvedValue(translateProviderList() as never);
    const selected = translateChannelOf(TRANSLATE_PROVIDERS[0]!);
    getAISettings.mockResolvedValueOnce(
      recommendSceneSettings({
        translateChannel: selected,
        translateChannels: [selected],
      }) as never,
    );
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
    const channelItem = screen.getByText("Google 翻译");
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

  it("未选通道时直接显示空态与未选通道添加按钮", async () => {
    fetchProviders.mockResolvedValue(translateProviderList() as never);
    getAISettings.mockResolvedValueOnce(
      recommendSceneSettings({ translateChannel: "", translateChannels: [] }) as never,
    );
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();

    expect(screen.getByText("ai_settings.translate_channels_empty")).toBeTruthy();
    expect(screen.queryByText("ai_settings.translate_channel_hint")).toBeNull();
    // 未选通道全部以添加按钮形式出现
    for (const provider of TRANSLATE_PROVIDERS) {
      expect(screen.getByText(provider.label)).toBeTruthy();
    }
  });

  it("无可用翻译插件时显示空态说明，不出现任何通道", async () => {
    fetchProviders.mockResolvedValue([]);
    getAISettings.mockResolvedValueOnce(
      recommendSceneSettings({ translateChannel: "", translateChannels: [] }) as never,
    );
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();

    expect(screen.getByText("ai_settings.translate_channels_no_provider")).toBeTruthy();
    expect(screen.queryAllByTitle("ai_settings.translate_channel_remove")).toHaveLength(0);
  });

  it("插件停用后已选通道继续保留并标记不可用，打开设置不会自动删掉配置", async () => {
    fetchProviders.mockResolvedValue(
      translateProviderList([TRANSLATE_PROVIDERS[0]!]) as never,
    );
    const available = translateChannelOf(TRANSLATE_PROVIDERS[0]!);
    const unavailable = "plugin:ghost.gone";
    getAISettings.mockResolvedValueOnce(
      recommendSceneSettings({
        translateChannel: available,
        translateChannels: [available, unavailable],
      }) as never,
    );
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();

    expect(screen.getByText("Google 翻译")).toBeTruthy();
    const unavailableNode = screen.getByText("ai_settings.translate_channel_unavailable");
    expect(unavailableNode).toBeTruthy();
    expect(unavailableNode.closest("li")!.className).toContain("opacity-65");
    expect(screen.getAllByTitle("ai_settings.translate_channel_remove")).toHaveLength(2);

    // 超过行为区自动保存防抖时间，确认不可用通道不会被静默剔除后落库
    await new Promise((resolve) => setTimeout(resolve, 1000));
    expect(updateAISettings).not.toHaveBeenCalled();
  });

  it("翻译通道列表整行直接拖动排序并保留删除按钮，上下箭头已移除", async () => {
    fetchProviders.mockResolvedValue(translateProviderList() as never);
    const first = translateChannelOf(TRANSLATE_PROVIDERS[0]!);
    const second = translateChannelOf(TRANSLATE_PROVIDERS[1]!);
    getAISettings.mockResolvedValueOnce(
      recommendSceneSettings({
        translateChannel: first,
        translateChannels: [first, second],
      }) as never,
    );
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));
    await gotoBehavior();

    const googleNode = screen.getByText("Google 翻译");
    const youdaoNode = screen.getByText("有道翻译");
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
    expect(screen.getByText("微软翻译")).toBeTruthy();
    expect(screen.getByText("哔哩哔哩翻译")).toBeTruthy();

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

const TRANSLATE_PROVIDERS = [
  { pluginId: "google", id: "web", label: "Google 翻译" },
  { pluginId: "youdao", id: "web", label: "有道翻译" },
  { pluginId: "microsoft", id: "web", label: "微软翻译" },
  { pluginId: "bilibili", id: "web", label: "哔哩哔哩翻译" },
] as const;

function translateProviderList(
  selection: ReadonlyArray<{ pluginId: string; id: string; label: string }> = TRANSLATE_PROVIDERS,
) {
  return selection.map((p, index) => ({
    kind: "translate" as const,
    pluginId: p.pluginId,
    id: p.id,
    label: p.label,
    order: index,
    selected: false,
  }));
}

const translateChannelOf = (p: { pluginId: string; id: string }) =>
  `plugin:${p.pluginId}.${p.id}`;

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

  it("阅读判定指向已删除的提供商：下拉标签显示不会判定", async () => {
    getAISettings.mockResolvedValueOnce(
      recommendSceneSettings({ sceneRecommendJudge: "provider:gone" }) as never,
    );
    renderSettings();
    await waitFor(() =>
      expect(screen.getByText("ai_settings.scene_recommend_judge")).toBeTruthy(),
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
    fetchProviders.mockResolvedValue(
      translateProviderList([TRANSLATE_PROVIDERS[0]!]) as never,
    );
    const selected = translateChannelOf(TRANSLATE_PROVIDERS[0]!);
    getAISettings.mockResolvedValueOnce(
      recommendSceneSettings({
        translateChannel: selected,
        translateChannels: [selected],
      }) as never,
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
    fetchProviders.mockResolvedValue(translateProviderList() as never);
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

  it("关闭设置时：仅展开的空草稿不会阻断行为区改动落库", async () => {
    const initial = {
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
    };
    getAISettings.mockResolvedValueOnce(initial as never);
    updateAISettings.mockImplementation(
      async (p) => ({ ...initial, ...p }) as never,
    );
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));

    // 展开新建面板但一个字没填、也没有模型
    fireEvent.click(
      screen.getByRole("button", { name: "ai_settings.add_provider" }),
    );
    await waitFor(() =>
      expect(screen.getByTestId("provider-editor-panel")).toBeTruthy(),
    );
    await gotoBehavior();
    const toggle = rowWithLabel("ai_settings.auto_translate").querySelector(
      '[role="switch"]',
    )!;
    fireEvent.click(toggle);

    const entry = getDirtySettings().find(
      (e) => e.label === "settings.dirty_label_ai",
    );
    expect(entry?.save).toBeTruthy();
    await entry!.save!();

    await waitFor(() => expect(updateAISettings).toHaveBeenCalledTimes(1));
    const payload = updateAISettings.mock.calls[0]?.[0] as Record<string, unknown>;
    expect(payload.autoTranslate).toBe(true);
    expect(payload.providers).toEqual([]);
    expect(screen.queryByText("ai_settings.model_required")).toBeNull();
  });

  it("关闭设置时：草稿不合法保存失败，行为区改动仍单独落库", async () => {
    const initial = {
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
    };
    getAISettings.mockResolvedValueOnce(initial as never);
    updateAISettings.mockImplementation(
      async (p) => ({ ...initial, ...p }) as never,
    );
    renderSettings();
    await waitFor(() => screen.getByText("ai_settings.providers"));

    fireEvent.click(
      screen.getByRole("button", { name: "ai_settings.add_provider" }),
    );
    await waitFor(() =>
      expect(screen.getByTestId("provider-editor-panel")).toBeTruthy(),
    );
    // 只填 Base URL、没有模型：草稿已脏但暂时不合法
    fireEvent.change(
      screen.getByPlaceholderText("https://openrouter.ai/api/v1"),
      { target: { value: "https://api.example.com/v1" } },
    );
    await gotoBehavior();
    const toggle = rowWithLabel("ai_settings.auto_translate").querySelector(
      '[role="switch"]',
    )!;
    fireEvent.click(toggle);

    const entry = getDirtySettings().find(
      (e) => e.label === "settings.dirty_label_ai",
    );
    const saveResult = await entry!.save!();
    expect(saveResult).toBe(false);

    await waitFor(() => expect(updateAISettings).toHaveBeenCalled());
    const payload = updateAISettings.mock.calls[0]?.[0] as Record<string, unknown>;
    expect(payload.autoTranslate).toBe(true);
    expect(payload.providers).toEqual([]);
    // 保存失败后切回模型子标签并滚到编辑区，错误不能被藏在行为页后面
    await waitFor(() =>
      expect(screen.getAllByText("ai_settings.model_required").length).toBeGreaterThan(0),
    );
    expect(
      screen.getByTestId("provider-editor-panel").getAttribute("data-step"),
    ).toBe("models");
  });

  it("关闭设置时：行内编辑草稿与行为改动同时落库，不互相覆盖", async () => {
    const initial = {
      provider: "openai",
      apiKey: "sk-a",
      baseUrl: "https://api.openai.com/v1",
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
      activeProviderId: "p1",
      providers: [
        {
          id: "p1",
          provider: "openai",
          name: "主力",
          apiKey: "sk-a",
          baseUrl: "https://api.openai.com/v1",
          model: "gpt-4o-mini",
          models: ["gpt-4o-mini"],
        },
      ],
    };
    getAISettings.mockResolvedValueOnce(initial as never);
    updateAISettings.mockImplementation(
      async (p) => ({ ...initial, ...p }) as never,
    );
    renderSettings();
    await waitFor(() =>
      expect(screen.getByTestId("provider-item-p1")).toBeTruthy(),
    );

    fireEvent.click(
      within(screen.getByTestId("provider-item-p1")).getByRole("button", {
        name: "actions.edit",
      }),
    );
    await waitFor(() =>
      expect(screen.getByTestId("provider-editor-panel")).toBeTruthy(),
    );
    fireEvent.change(
      screen.getByPlaceholderText("ai_settings.provider_name_placeholder"),
      { target: { value: "主力改" } },
    );

    // 编辑未保存时切到行为区改开关，再关闭设置（走 dirty store 的 save）
    await gotoBehavior();
    const toggle = rowWithLabel("ai_settings.auto_translate").querySelector(
      '[role="switch"]',
    )!;
    fireEvent.click(toggle);

    const entry = getDirtySettings().find(
      (e) => e.label === "settings.dirty_label_ai",
    );
    expect(entry?.save).toBeTruthy();
    expect(await entry!.save!()).toBe(true);

    await waitFor(() =>
      expect(updateAISettings.mock.calls.length).toBeGreaterThanOrEqual(2),
    );
    const last = updateAISettings.mock.calls.at(-1)?.[0] as Record<
      string,
      unknown
    >;
    expect(last.autoTranslate).toBe(true);
    const lastProviders = last.providers as Array<Record<string, unknown>>;
    expect(lastProviders[0]?.name).toBe("主力改");
    expect((lastProviders[0]?.models as string[])?.[0]).toBe("gpt-4o-mini");
  });



  it("行内编辑与删除确认条支持键盘焦点回退和 Esc 取消", async () => {
    const initial = {
      provider: "openai",
      apiKey: "sk-a",
      baseUrl: "https://api.openai.com/v1",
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
      activeProviderId: "p1",
      providers: [
        {
          id: "p1",
          provider: "openai",
          name: "主力",
          apiKey: "sk-a",
          baseUrl: "https://api.openai.com/v1",
          model: "gpt-4o-mini",
          models: ["gpt-4o-mini"],
        },
      ],
    };
    getAISettings.mockResolvedValueOnce(initial as never);
    renderSettings();
    await waitFor(() =>
      expect(screen.getByTestId("provider-item-p1")).toBeTruthy(),
    );

    const editButton = screen.getByTestId("provider-edit-p1");
    fireEvent.click(editButton);
    const panel = await screen.findByTestId("provider-editor-panel");
    expect(panel.getAttribute("role")).toBe("region");
    expect(panel.getAttribute("aria-labelledby")).toBe(
      "provider-editor-p1-title",
    );
    expect(editButton.getAttribute("aria-controls")).toBe("provider-editor-p1");
    await waitFor(() => expect(document.activeElement).toBe(panel));

    // 收起编辑区后焦点回到触发的「编辑」按钮
    fireEvent.click(
      screen.getByRole("button", { name: "ai_settings.collapse_editor" }),
    );
    await waitFor(() => expect(document.activeElement).toBe(editButton));
    expect(screen.queryByTestId("provider-editor-panel")).toBeNull();

    // 删除确认条自动聚焦「取消」，Esc 可取消并把焦点还给垃圾桶
    const deleteButton = screen.getByTestId("provider-delete-p1");
    fireEvent.click(deleteButton);
    const confirm = await screen.findByTestId("provider-delete-confirm-p1");
    const cancel = within(confirm).getByRole("button", {
      name: "actions.cancel",
    });
    await waitFor(() => expect(document.activeElement).toBe(cancel));
    expect(confirm.getAttribute("aria-labelledby")).toBe(
      "provider-delete-title-p1",
    );
    fireEvent.keyDown(cancel, { key: "Escape" });
    await waitFor(() =>
      expect(screen.queryByTestId("provider-delete-confirm-p1")).toBeNull(),
    );
    await waitFor(() => expect(document.activeElement).toBe(deleteButton));
  });
});
