import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, cleanup, fireEvent, waitFor, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";

import { AISettings } from "./AISettings";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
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
  updateAISettings: vi.fn(async () => ({})),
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
