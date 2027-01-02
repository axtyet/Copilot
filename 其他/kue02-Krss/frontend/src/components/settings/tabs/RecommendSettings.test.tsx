import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, cleanup, fireEvent, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { RecommendSettings } from "./RecommendSettings";
import {
  EntryDiagnosisSection,
  MemoryProviderSection,
  ProfileEffectiveInfo,
  QualitySection,
  RescoreSettingRow,
} from "./RecommendAdvancedSections";
import type { MemoryStatus } from "@/types/api";
import type { QualityHistoryResponse } from "@/types/settings";

const hoisted = vi.hoisted(() => ({
  getRecommendPreferences: vi.fn(async () => ({ explorationLevel: "standard" })),
  updateRecommendPreferences: vi.fn(async (p: { explorationLevel: string }) => p),
  getAISettings: vi.fn(async () => ({
    provider: "openai",
    apiKey: "",
    baseUrl: "",
    model: "gpt-4o-mini",
    requestOptions: {},
    summaryLanguage: "zh-CN",
    fallbackToModel: true,
    useProxy: false,
    autoTranslate: false,
    autoSummary: false,
    qualityRescoreOnFullText: true,
    rateLimit: 0,
    providers: [],
    activeProviderId: "",
    sceneRecommendProfile: "",
    sceneRecommendJudge: "",
  })),
  updateAISettings: vi.fn(async (payload: Record<string, unknown>) => payload),
  scoreRecentQuality: vi.fn(async () => ({ items: {} })),
  getQualityHistory: vi.fn(
    async (_limit = 20): Promise<QualityHistoryResponse> => ({ scored: [] }),
  ),
  getReadingProfile: vi.fn(async () => ({
    learned: "想看：\n- AI 编程",
    learnedAt: "2026-12-31T00:00:00Z",
    shortTerm: "最近多读了播客",
    shortTermAt: "2026-12-31T01:00:00Z",
  })),
  learnReadingProfile: vi.fn(async () => ({
    learned: "重建后的画像",
    learnedAt: "2026-12-31T02:00:00Z",
  })),
  clearReadingProfileLearned: vi.fn(async () => undefined),
  listRecommendConstraints: vi.fn(async () => ({
    items: [
      { id: 1, dimension: "author", value: "author-key", label: "某作者" },
      { id: "c2", dimension: "tag", value: "12", label: "营销推广" },
    ],
  })),
  deleteRecommendConstraint: vi.fn(async () => ({ revoked: true })),
  diagnoseRecommendEntry: vi.fn(async () => ({
    entryId: "e1",
    entryTitle: "某篇文章",
    entryAuthor: "某作者",
    entryTags: ["独立游戏", "测评"],
    recommended: false,
    position: undefined,
    score: 0.42,
    reasons: [{ type: "interest", label: "兴趣匹配", impact: "+" }],
    trace: [{ key: "interest", label: "兴趣分", delta: 0.4 }],
    skipReasons: ["low_score"],
    constraintHits: [
      { dimension: "tag", value: "12", label: "营销推广" },
    ],
    constraintMultiplier: 0.5,
    externalMemory: [{ id: "m1", title: "外部记忆片段", bonus: 0.08 }],
    memoryBonus: 0.08,
  })),
  getRecommendMemoryStatus: vi.fn(async (): Promise<MemoryStatus> => ({
    configured: true,
    provider: { kind: "memory", pluginId: "mem", id: "default", label: "本地记忆", selected: true },
    connected: true,
    lastRecallAt: "2026-12-31T03:00:00Z",
    cacheExpiresAt: "2026-12-31T03:05:00Z",
    itemCount: 9,
    lastError: "",
  })),
  refreshRecommendMemory: vi.fn(async () => undefined),
  fetchProviders: vi.fn(async () => [
    {
      kind: "memory",
      pluginId: "mem-plugin",
      id: "local",
      label: "本地记忆",
      order: 0,
      selected: true,
    },
  ]),
  selectProvider: vi.fn(async () => undefined),
  clearPluginProvider: vi.fn(async () => ({ cleared: true })),
}));

const stableT = vi.hoisted(() => (key: string, options?: Record<string, unknown>) =>
  options ? `${key}|${JSON.stringify(options)}` : key,
);
vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: stableT }),
}));

vi.mock("@/api", () => ({
  ApiError: class extends Error {},
  getRecommendPreferences: hoisted.getRecommendPreferences,
  updateRecommendPreferences: hoisted.updateRecommendPreferences,
  getAISettings: hoisted.getAISettings,
  updateAISettings: hoisted.updateAISettings,
  scoreRecentQuality: hoisted.scoreRecentQuality,
  getQualityHistory: hoisted.getQualityHistory,
  getReadingProfile: hoisted.getReadingProfile,
  learnReadingProfile: hoisted.learnReadingProfile,
  clearReadingProfileLearned: hoisted.clearReadingProfileLearned,
  listRecommendConstraints: hoisted.listRecommendConstraints,
  deleteRecommendConstraint: hoisted.deleteRecommendConstraint,
  diagnoseRecommendEntry: hoisted.diagnoseRecommendEntry,
  getRecommendMemoryStatus: hoisted.getRecommendMemoryStatus,
  refreshRecommendMemory: hoisted.refreshRecommendMemory,
}));

vi.mock("@/plugins/api", () => ({
  fetchProviders: hoisted.fetchProviders,
  selectProvider: hoisted.selectProvider,
  clearPluginProvider: hoisted.clearPluginProvider,
  MEMORY_PROVIDER_KIND: "memory",
}));

vi.mock("@/stores/toast-store", () => ({
  showToast: vi.fn(),
  showKeyedToast: vi.fn(),
  copyToClipboard: vi.fn(async () => true),
}));

const openWithTab = vi.fn();
vi.mock("@/stores/settings-modal-store", () => ({
  useSettingsModalStore: {
    getState: () => ({ openWithTab }),
  },
}));

function renderWithProvider(node: React.ReactElement) {
  return render(
    <QueryClientProvider client={new QueryClient()}>{node}</QueryClientProvider>,
  );
}

const CARD_TEST_IDS = [
  "recommend-card-explore",
  "recommend-card-profile",
  "recommend-card-constraints",
  "recommend-card-quality",
  "recommend-card-memory",
] as const;

beforeEach(() => {
  cleanup();
  vi.clearAllMocks();
  openWithTab.mockClear();
});

describe("RecommendSettings 推荐设置页", () => {
  it("五张标准卡片按固定顺序排列，标题均为 h2，卡片内无嵌套 section、无裸 h3", async () => {
    renderWithProvider(<RecommendSettings />);
    await waitFor(() =>
      expect(screen.getByText("recommend_settings.constraints_title")).toBeTruthy(),
    );

    const headings = Array.from(document.querySelectorAll("h2")).map((h) => h.textContent);
    expect(headings).toEqual([
      "recommend_settings.group_explore_title",
      "recommend_settings.profile_section",
      "recommend_settings.constraints_title",
      "recommend_settings.group_quality_title",
      "recommend_settings.memory_title",
    ]);

    for (const testId of CARD_TEST_IDS) {
      const card = document.querySelector(`[data-testid="${testId}"]`);
      expect(card, testId).toBeTruthy();
      expect(card!.tagName).toBe("SECTION");
      expect(card!.className).toContain("rounded-2xl");
      expect(card!.className).toContain("border");
      // 卡片内不得再嵌套 section（无 Card 套 Card）
      expect(card!.querySelectorAll("section")).toHaveLength(0);
    }
    // 页面不再出现裸 h3
    expect(document.querySelectorAll("h3")).toHaveLength(0);
  });

  it("只读展示长期画像与短期变化，并列出已减少的约束", async () => {
    renderWithProvider(<RecommendSettings />);
    await waitFor(() =>
      expect(screen.getByTestId("reading-profile-learned")).toBeTruthy(),
    );
    expect(screen.getByText("最近多读了播客")).toBeTruthy();
    expect(screen.getByText("某作者")).toBeTruthy();
    expect(screen.getByText("营销推广")).toBeTruthy();
  });

  it("撤销约束调用 deleteRecommendConstraint 并移除该行（数字 id 原样透传）", async () => {
    renderWithProvider(<RecommendSettings />);
    await waitFor(() => screen.getByText("某作者"));
    const undoButtons = screen.getAllByText("recommend_settings.constraint_undo");
    fireEvent.click(undoButtons[0]!);
    await waitFor(() =>
      expect(hoisted.deleteRecommendConstraint).toHaveBeenCalledWith(1),
    );
  });

  it("点重建画像调用 learnReadingProfile", async () => {
    renderWithProvider(<RecommendSettings />);
    await waitFor(() => screen.getByTestId("reading-profile-learned"));
    fireEvent.click(screen.getByText("recommend_settings.profile_rebuild"));
    await waitFor(() => expect(hoisted.learnReadingProfile).toHaveBeenCalledTimes(1));
  });

  it("约束为空时展示空态", async () => {
    hoisted.listRecommendConstraints.mockResolvedValueOnce({ items: [] });
    renderWithProvider(<RecommendSettings />);
    await waitFor(() =>
      expect(screen.getByText("recommend_settings.constraints_empty")).toBeTruthy(),
    );
  });

  it("画像为空（冷启动）时展示空态文案，不渲染 learned 区块", async () => {
    hoisted.getReadingProfile.mockResolvedValueOnce({
      learned: "",
      learnedAt: "",
      shortTerm: "",
      shortTermAt: "",
    });
    renderWithProvider(<RecommendSettings />);
    await waitFor(() =>
      expect(screen.getByText("recommend_settings.profile_learned_empty")).toBeTruthy(),
    );
    expect(screen.queryByTestId("reading-profile-learned")).toBeNull();
  });

  it("画像生效场景、长期画像与重建/清空按钮同在阅读画像卡内，画像正文只出现一次", async () => {
    renderWithProvider(<RecommendSettings />);
    await waitFor(() =>
      expect(screen.getByTestId("reading-profile-learned")).toBeTruthy(),
    );

    const card = document.querySelector('[data-testid="recommend-card-profile"]')!;
    expect(card.querySelector('[data-testid="reading-profile-scenes"]')).toBeTruthy();
    expect(card.querySelector('[data-testid="reading-profile-learned"]')).toBeTruthy();
    expect(card.querySelectorAll('[data-testid="reading-profile-learned"]')).toHaveLength(1);
    expect(card.querySelector('[data-testid="reading-profile-generate-provider"]')).toBeTruthy();
    expect(card.querySelector('[data-testid="reading-profile-judge-provider"]')).toBeTruthy();
    expect(card.querySelector('[data-testid="reading-profile-go-scenes"]')).toBeTruthy();
    expect(card.textContent).toContain("recommend_settings.profile_rebuild");
    expect(card.textContent).toContain("recommend_settings.profile_clear");
  });

  it("内容质量卡内含重打分开关与打分按钮", async () => {
    renderWithProvider(<RecommendSettings />);
    await waitFor(() =>
      expect(
        screen.getByRole("button", {
          name: "recommend_settings.quality_score_recent",
        }),
      ).toBeTruthy(),
    );
    const card = document.querySelector('[data-testid="recommend-card-quality"]')!;
    expect(card.querySelector('[role="switch"]')).toBeTruthy();
    expect(
      card.querySelector('[aria-label="recommend_settings.quality_rescore_on_full_text"]'),
    ).toBeTruthy();
  });

  it("外部记忆卡标题为「外部记忆（可选）」并展示已连接状态", async () => {
    renderWithProvider(<RecommendSettings />);
    await waitFor(() =>
      expect(screen.getByText("recommend_settings.memory_connected")).toBeTruthy(),
    );
    const card = document.querySelector('[data-testid="recommend-card-memory"]')!;
    expect(card.querySelector("h2")!.textContent).toBe("recommend_settings.memory_title");
  });
});

describe("EntryDiagnosisSection 条目诊断", () => {
  it("输入条目 ID 后调诊断接口并展示作者/标签/拆解/未进入/跳过原因", async () => {
    renderWithProvider(<EntryDiagnosisSection />);
    fireEvent.change(
      screen.getByLabelText("recommend_settings.diagnosis_placeholder"),
      { target: { value: "e1" } },
    );
    fireEvent.click(screen.getByText("recommend_settings.diagnosis_run"));
    await waitFor(() => expect(hoisted.diagnoseRecommendEntry).toHaveBeenCalledWith("e1"));

    await waitFor(() => expect(screen.getByText("某篇文章")).toBeTruthy());
    expect(
      screen.getByText((content) => content.includes("某作者")),
    ).toBeTruthy();
    expect(screen.getByText("独立游戏")).toBeTruthy();
    expect(screen.getByText("测评")).toBeTruthy();
    expect(screen.getByText("兴趣分")).toBeTruthy();
    expect(screen.getByText("recommend_settings.diagnosis_out")).toBeTruthy();
    expect(screen.getByText("low_score")).toBeTruthy();
    expect(screen.getByText("营销推广")).toBeTruthy();
    expect(screen.getByText("外部记忆片段")).toBeTruthy();
  });
});

describe("MemoryProviderSection 外部记忆", () => {
  it("拉取提供方与状态并展示已连接", async () => {
    renderWithProvider(<MemoryProviderSection />);
    await waitFor(() => expect(hoisted.fetchProviders).toHaveBeenCalledWith("memory"));
    await waitFor(() =>
      expect(screen.getByText("recommend_settings.memory_connected")).toBeTruthy(),
    );
  });

  it("清除已选提供方后回到未配置态（不再显示已连接/清除按钮）", async () => {
    renderWithProvider(<MemoryProviderSection />);
    await waitFor(() =>
      expect(screen.getByText("recommend_settings.memory_connected")).toBeTruthy(),
    );
    hoisted.getRecommendMemoryStatus.mockResolvedValue({
      configured: false,
      provider: null,
      connected: false,
      lastRecallAt: "",
      cacheExpiresAt: "",
      itemCount: 0,
      lastError: "",
    });
    fireEvent.click(screen.getByText("recommend_settings.memory_clear"));
    await waitFor(() =>
      expect(hoisted.clearPluginProvider).toHaveBeenCalledWith("memory"),
    );
    await waitFor(() =>
      expect(screen.getByText("recommend_settings.memory_not_configured")).toBeTruthy(),
    );
    expect(screen.queryByText("recommend_settings.memory_connected")).toBeNull();
    expect(screen.queryByText("recommend_settings.memory_clear")).toBeNull();
  });

  it("provider 为 null / 未配置时不崩溃，展示「未配置」", async () => {
    hoisted.getRecommendMemoryStatus.mockResolvedValueOnce({
      configured: false,
      provider: null,
      connected: false,
      lastRecallAt: "",
      cacheExpiresAt: "",
      itemCount: 0,
      lastError: "",
    });
    renderWithProvider(<MemoryProviderSection />);
    await waitFor(() =>
      expect(screen.getByText("recommend_settings.memory_not_configured")).toBeTruthy(),
    );
    expect(screen.queryByText("recommend_settings.memory_connected")).toBeNull();
  });
});

describe("ProfileEffectiveInfo 阅读画像生效场景", () => {
  it("未配置时展示两条未配置提示，点「去设置场景」跳 AI 设置页", async () => {
    renderWithProvider(<ProfileEffectiveInfo />);
    await waitFor(() =>
      expect(
        screen.getByTestId("reading-profile-generate-provider"),
      ).toBeTruthy(),
    );
    expect(
      screen.getByTestId("reading-profile-generate-provider").textContent,
    ).toBe("recommend_settings.profile_effective_generate_unset");
    expect(
      screen.getByTestId("reading-profile-judge-provider").textContent,
    ).toBe("recommend_settings.profile_effective_judge_unset");

    fireEvent.click(screen.getByTestId("reading-profile-go-scenes"));
    expect(openWithTab).toHaveBeenCalledWith("ai");
  });

  it("拉取失败时展示错误提示，不崩溃", async () => {
    hoisted.getAISettings.mockRejectedValueOnce(new Error("boom"));
    renderWithProvider(<ProfileEffectiveInfo />);
    await waitFor(() =>
      expect(
        screen.getByText("recommend_settings.profile_effective_load_failed"),
      ).toBeTruthy(),
    );
  });
});

describe("QualitySection 内容质量", () => {
  function makeRows(length: number) {
    return Array.from({ length }, (_, i) => ({
      entryId: String(i + 1),
      feed: "测试订阅",
      scoredAt: "2027-01-01T00:00:00Z",
      entry: {
        title: `测试条目 ${i + 1}`,
        quality: 80,
        category: "article",
        isAd: false,
        adProb: 0,
        isClickbait: false,
        clickbaitProb: 0,
        confidence: 0.9,
        model: "test-model",
        providerName: "test",
      },
    }));
  }

  it("挂载拉取历史记录，空态展示；点打分按钮调用 scoreRecentQuality", async () => {
    renderWithProvider(<QualitySection />);
    await waitFor(() => expect(hoisted.getQualityHistory).toHaveBeenCalled());
    await waitFor(() =>
      expect(screen.getByText("recommend_settings.quality_empty")).toBeTruthy(),
    );

    fireEvent.click(
      screen.getByRole("button", {
        name: "recommend_settings.quality_score_recent",
      }),
    );
    await waitFor(() =>
      expect(hoisted.scoreRecentQuality).toHaveBeenCalledWith(5),
    );
  });

  it("打分失败时展示错误提示", async () => {
    hoisted.scoreRecentQuality.mockRejectedValueOnce(new Error("boom"));
    renderWithProvider(<QualitySection />);
    await waitFor(() =>
      expect(screen.getByText("recommend_settings.quality_empty")).toBeTruthy(),
    );
    fireEvent.click(
      screen.getByRole("button", {
        name: "recommend_settings.quality_score_recent",
      }),
    );
    await waitFor(() =>
      expect(
        screen.getByText("recommend_settings.quality_failed"),
      ).toBeTruthy(),
    );
  });

  it("历史默认折叠：表格/分页初始不挂载，展开后显示首页行与分页摘要，显示更多按 +20 请求", async () => {
    const rows = makeRows(22);
    hoisted.getQualityHistory.mockResolvedValueOnce({ scored: rows });
    hoisted.getQualityHistory.mockResolvedValueOnce({ scored: rows });
    renderWithProvider(<QualitySection />);

    await waitFor(() =>
      expect(screen.getByTestId("quality-history-toggle")).toBeTruthy(),
    );
    const toggle = screen.getByTestId("quality-history-toggle");
    expect(toggle.getAttribute("aria-expanded")).toBe("false");
    expect(toggle.getAttribute("aria-controls")).toBe("quality-history-body");
    expect(document.querySelector("#quality-history-body")).toBeNull();
    expect(screen.queryByText("测试条目 1")).toBeNull();
    expect(screen.queryByText("测试条目 11")).toBeNull();

    fireEvent.click(toggle);
    await waitFor(() => expect(screen.getByText("测试条目 1")).toBeTruthy());
    expect(document.querySelector("#quality-history-body")).toBeTruthy();
    expect(screen.queryByText("测试条目 11")).toBeNull();
    expect(
      screen.getByText((content) => content.includes("quality_history_summary")),
    ).toBeTruthy();

    fireEvent.click(screen.getByText("recommend_settings.quality_history_more"));
    await waitFor(() =>
      expect(hoisted.getQualityHistory).toHaveBeenCalledWith(40),
    );
  });

  it("打分成功后历史自动展开并回第一页", async () => {
    const rows = makeRows(22);
    hoisted.getQualityHistory.mockResolvedValueOnce({ scored: rows });
    hoisted.getQualityHistory.mockResolvedValueOnce({ scored: rows });
    renderWithProvider(<QualitySection />);

    await waitFor(() =>
      expect(screen.getByTestId("quality-history-toggle")).toBeTruthy(),
    );
    expect(document.querySelector("#quality-history-body")).toBeNull();

    fireEvent.click(
      screen.getByRole("button", {
        name: "recommend_settings.quality_score_recent",
      }),
    );
    await waitFor(() =>
      expect(document.querySelector("#quality-history-body")).toBeTruthy(),
    );
    expect(screen.getByText("测试条目 1")).toBeTruthy();
  });
});

describe("RescoreSettingRow 全文后重打分", () => {
  async function renderEnabledSwitch() {
    renderWithProvider(<RescoreSettingRow />);
    await waitFor(() => expect(screen.getByRole("switch")).toBeTruthy());
    const toggle = screen.getByRole("switch") as HTMLButtonElement;
    await waitFor(() => expect(toggle.disabled).toBe(false));
    return toggle;
  }

  it("初始为开启态，切换关闭时调用 updateAISettings 保存", async () => {
    const toggle = await renderEnabledSwitch();
    expect(toggle.getAttribute("data-state")).toBe("checked");

    fireEvent.click(toggle);
    await waitFor(() =>
      expect(hoisted.updateAISettings).toHaveBeenCalledWith(
        expect.objectContaining({ qualityRescoreOnFullText: false }),
      ),
    );
  });

  it("保存失败时回滚到原状态并展示错误", async () => {
    hoisted.updateAISettings.mockRejectedValueOnce(new Error("boom"));
    const toggle = await renderEnabledSwitch();
    fireEvent.click(toggle);
    await waitFor(() =>
      expect(
        screen.getByText("recommend_settings.rescore_save_failed"),
      ).toBeTruthy(),
    );
    expect(screen.getByRole("switch").getAttribute("data-state")).toBe(
      "checked",
    );
  });
});
