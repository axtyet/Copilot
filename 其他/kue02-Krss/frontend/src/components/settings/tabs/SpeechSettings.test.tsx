import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  cleanup,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from "@testing-library/react";

import { SpeechSettings } from "./SpeechSettings";
import { REALTIME_VOICES } from "@/lib/speech/tts-defaults";

/** t：回显 key；带 voices 插值参数时一并回显，便于断言 {{voices}} 链路 */
vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, opts?: Record<string, unknown>) =>
      opts && "voices" in opts ? `${key}|${String(opts.voices)}` : key,
  }),
}));

const { getAISettings, isSpeechSupported } = vi.hoisted(() => ({
  getAISettings: vi.fn(
    async (): Promise<{ providers: unknown[]; baseUrl?: string }> => ({
      providers: [],
    }),
  ),
  isSpeechSupported: vi.fn(() => true),
}));

vi.mock("@/api", () => ({
  getAISettings,
}));

const uiMocks = vi.hoisted(() => ({ setUISetting: vi.fn() }));

/** 当前生效的 UI 设置值；每个用例可在渲染前覆盖对应键 */
const uiValues = vi.hoisted(() => ({
  ttsEngine: "browser" as "browser" | "cloud",
  ttsRate: 1,
  ttsVoiceURI: "",
  ttsCloudModel: "",
  ttsCloudVoice: "",
  ttsProviderId: "",
}));

vi.mock("@/hooks/useUISettings", () => ({
  setUISetting: uiMocks.setUISetting,
  useUISettingKey: (key: keyof typeof uiValues) => uiValues[key],
}));

vi.mock("@/lib/speech/browser-speech-engine", () => ({
  isSpeechSupported,
  listVoices: () => [],
}));

/** Realtime API 可用音色（直接取源常量，数组调整时断言自动跟随） */
const VOICES_TEXT = REALTIME_VOICES.join(", ");

/** 问号触发器（桌面分支 role=button、aria-label 为 common.more_info）挂在标签内 */
function hintTriggerOf(labelKey: string): HTMLElement | null {
  return within(screen.getByText(labelKey)).queryByRole("button", {
    name: "common.more_info",
  });
}

/** 强制 InfoHint 走触屏 Popover 分支（点击打开），以便断言问号里承载的说明内容 */
function mockCoarsePointer(): () => void {
  const original = window.matchMedia;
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
  return () => {
    window.matchMedia = original;
  };
}

beforeEach(() => {
  cleanup();
  getAISettings.mockClear();
  isSpeechSupported.mockReturnValue(true);
  uiMocks.setUISetting.mockClear();
  uiValues.ttsEngine = "browser";
  uiValues.ttsVoiceURI = "";
  uiValues.ttsCloudModel = "";
  uiValues.ttsCloudVoice = "";
  uiValues.ttsProviderId = "";
});

describe("SpeechSettings 说明文字收进问号", () => {
  it("云端引擎（非 Realtime）：引擎 / 服务商 / 模型 / 云端音色 4 个字段各挂一个问号，语速行无问号，内联说明不再铺开", async () => {
    uiValues.ttsEngine = "cloud";
    render(<SpeechSettings />);
    await waitFor(() => expect(getAISettings).toHaveBeenCalled());

    expect(hintTriggerOf("settings.tts_engine")).toBeTruthy();
    expect(hintTriggerOf("settings.tts_provider")).toBeTruthy();
    expect(hintTriggerOf("settings.tts_cloud_model")).toBeTruthy();
    expect(hintTriggerOf("settings.tts_cloud_voice")).toBeTruthy();
    // 非 Realtime 语速行不挂问号
    await waitFor(() => expect(hintTriggerOf("settings.tts_rate")).toBeNull());

    // 全页问号共 4 个；浏览器语音行不出现
    expect(
      screen.getAllByRole("button", { name: "common.more_info" }),
    ).toHaveLength(4);
    expect(screen.queryByText("settings.tts_voice")).toBeNull();

    // 说明文案不作为内联文本直接展示（只由问号触发器承载）
    for (const hintKey of [
      "settings.tts_engine_cloud_hint",
      "settings.tts_provider_hint",
      "settings.tts_cloud_model_hint",
      "settings.tts_cloud_voice_hint",
    ]) {
      expect(screen.queryByText(hintKey)).toBeNull();
    }
  });

  it("浏览器引擎：仅「语音」字段挂一个问号；不支持 Web Speech 的警告仍内联", async () => {
    isSpeechSupported.mockReturnValue(false);
    render(<SpeechSettings />);
    await waitFor(() => expect(getAISettings).toHaveBeenCalled());

    expect(hintTriggerOf("settings.tts_voice")).toBeTruthy();
    expect(
      screen.getAllByRole("button", { name: "common.more_info" }),
    ).toHaveLength(1);

    // 云端三行标签不出现
    expect(screen.queryByText("settings.tts_provider")).toBeNull();
    expect(screen.queryByText("settings.tts_cloud_model")).toBeNull();
    expect(screen.queryByText("settings.tts_cloud_voice")).toBeNull();

    // 浏览器语音说明不内联铺开；引擎云端提示也不出现
    expect(screen.queryByText("settings.tts_voice_hint")).toBeNull();
    expect(screen.queryByText("settings.tts_engine_cloud_hint")).toBeNull();

    // 浏览器不支持的警告属于状态提示，保持内联
    expect(screen.getByText("entry.tts_unsupported")).toBeTruthy();
  });

  it("云端走 OpenAI Realtime 时：语速字段挂问号（说明走 tooltip），不内联铺开", async () => {
    uiValues.ttsEngine = "cloud";
    getAISettings.mockResolvedValueOnce({
      providers: [],
      baseUrl: "https://api.openai.com/v1",
    });
    render(<SpeechSettings />);

    await waitFor(() =>
      expect(hintTriggerOf("settings.tts_rate")).toBeTruthy(),
    );
    expect(
      screen.getAllByRole("button", { name: "common.more_info" }),
    ).toHaveLength(5);
    expect(
      screen.queryByText("settings.tts_cloud_realtime_rate_hint"),
    ).toBeNull();
  });

  it("触屏分支：点击问号后在 Popover 里展示完整说明（含 {{voices}} 插值）", async () => {
    uiValues.ttsEngine = "cloud";
    getAISettings.mockResolvedValueOnce({
      providers: [],
      baseUrl: "https://api.openai.com/v1",
    });
    const restoreMatchMedia = mockCoarsePointer();
    try {
      render(<SpeechSettings />);
      await waitFor(() =>
        expect(getAISettings).toHaveBeenCalled(),
      );

      const expected: Array<[string, string]> = [
        ["settings.tts_engine", "settings.tts_engine_cloud_hint"],
        ["settings.tts_provider", "settings.tts_provider_hint"],
        ["settings.tts_cloud_model", "settings.tts_cloud_model_hint"],
        [
          "settings.tts_cloud_voice",
          `settings.tts_cloud_voice_hint|${VOICES_TEXT}`,
        ],
        ["settings.tts_rate", "settings.tts_cloud_realtime_rate_hint"],
      ];
      for (const [labelKey, hintText] of expected) {
        const trigger = hintTriggerOf(labelKey);
        expect(trigger).toBeTruthy();
        await waitFor(() => expect(trigger).toBeTruthy());
        fireEvent.click(trigger!);
        await waitFor(() =>
          expect(screen.getByText(hintText)).toBeTruthy(),
        );
        fireEvent.click(trigger!);
        await waitFor(() =>
          expect(screen.queryByText(hintText)).toBeNull(),
        );
      }
    } finally {
      restoreMatchMedia();
    }
  });

  it("触屏分支：浏览器引擎的「语音」问号点击后展示说明", async () => {
    const restoreMatchMedia = mockCoarsePointer();
    try {
      render(<SpeechSettings />);
      await waitFor(() => expect(getAISettings).toHaveBeenCalled());

      const trigger = hintTriggerOf("settings.tts_voice");
      expect(trigger).toBeTruthy();
      fireEvent.click(trigger!);
      await waitFor(() =>
        expect(screen.getByText("settings.tts_voice_hint")).toBeTruthy(),
      );
    } finally {
      restoreMatchMedia();
    }
  });
});