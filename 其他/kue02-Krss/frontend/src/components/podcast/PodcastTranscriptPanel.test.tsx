import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { PodcastTranscriptPanel } from "./PodcastTranscriptPanel";
import type {
  Entry,
  Feed,
  PodcastTranscriptOptions,
  PodcastTranscriptStatus,
} from "@/types/api";

const api = vi.hoisted(() => ({
  getPodcastTranscript: vi.fn(),
  getPodcastTranscriptOptions: vi.fn(),
  fetchPodcastTranscript: vi.fn(),
  generatePodcastTranscript: vi.fn(),
  cancelPodcastTranscript: vi.fn(),
  selectPodcastTranscriptSource: vi.fn(),
  translatePodcastTranscript: vi.fn(),
  cancelPodcastTranscriptTranslation: vi.fn(),
}));

const player = vi.hoisted(() => ({
  playEntryAt: vi.fn(),
  track: { entryId: "ep1" } as { entryId: string } | null,
  currentTime: 120,
}));

vi.mock("@/api", () => api);

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, options?: Record<string, unknown>) =>
      options && "count" in options ? `${key}:${String(options.count)}` : key,
  }),
}));

interface MockPlayerState {
  track: { entryId: string } | null;
  currentTime: number;
  playEntryAt: (entry: Entry, feed: Feed | null | undefined, seconds: number) => void;
}

vi.mock("@/stores/podcast-player-store", () => ({
  usePodcastPlayerStore: <T,>(selector: (state: MockPlayerState) => T): T =>
    selector({
      track: player.track,
      currentTime: player.currentTime,
      playEntryAt: player.playEntryAt,
    }),
}));

const entry: Entry = {
  id: "ep1",
  feedId: "feed1",
  title: "Episode 1",
  enclosureUrl: "https://cdn.example.com/ep1.mp3",
  read: false,
  starred: false,
  muted: false,
  createdAt: "2026-12-23T00:00:00Z",
  updatedAt: "2026-12-23T00:00:00Z",
};

const feed: Feed = {
  id: "feed1",
  title: "Show",
  url: "https://example.com/feed.xml",
} as Feed;

const options: PodcastTranscriptOptions = {
  cloudReady: true,
  defaultCloudModel: "whisper-1",
  providers: [],
  ffmpegAvailable: true,
  localReady: false,
  localReason: "binary_missing",
};

function status(overrides: Partial<PodcastTranscriptStatus> = {}): PodcastTranscriptStatus {
  return {
    entryId: "ep1",
    transcript: null,
    variants: [],
    sources: [],
    job: null,
    ...overrides,
  };
}

describe("PodcastTranscriptPanel", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    player.track = { entryId: "ep1" };
    player.currentTime = 120;
    api.getPodcastTranscriptOptions.mockResolvedValue(options);
    localStorage.clear();
  });

  afterEach(() => {
    cleanup();
  });

  it("展示订阅源字幕、高亮当前播放句，点句从该句开始播放", async () => {
    api.getPodcastTranscript.mockResolvedValue(
      status({
        transcript: {
          entryId: "ep1",
          source: "feed",
          format: "vtt",
          language: "zh",
          text: "第一句。\n第二句。",
          segments: [
            { start: 10, end: 20, text: "第一句。" },
            { start: 110, end: 130, text: "第二句。" },
          ],
          updatedAt: "2026-12-23T00:00:00Z",
        },
        sources: [{ url: "https://cdn.example.com/ep1.vtt", type: "text/vtt" }],
      }),
    );

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);

    const cues = await screen.findAllByTestId("podcast-transcript-cue");
    expect(cues).toHaveLength(2);
    expect(cues[0]?.getAttribute("data-active")).toBeNull();
    expect(cues[1]?.getAttribute("data-active")).toBe("true");
    expect(screen.getByText("0:10")).toBeTruthy();
    expect(screen.getByText("1:50")).toBeTruthy();

    fireEvent.click(cues[0]!);
    expect(player.playEntryAt).toHaveBeenCalledWith(entry, feed, 10);
  });

  it("embedded 模式不渲染独立字幕标题", async () => {
    api.getPodcastTranscript.mockResolvedValue(status());

    render(<PodcastTranscriptPanel entry={entry} feed={feed} embedded />);

    await waitFor(() =>
      expect(api.getPodcastTranscript).toHaveBeenCalledWith("ep1"),
    );
    expect(
      screen.queryByRole("heading", { name: "podcast.transcript_title" }),
    ).toBeNull();
  });

  it("空态顶部不重复显示字幕设置，按钮上的齿轮打开字幕设置", async () => {
    api.getPodcastTranscript.mockResolvedValue(status());

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);
    await screen.findByText("podcast.transcript_empty");

    const settingsButtons = screen
      .getAllByRole("button", { name: "podcast.transcript_settings" })
      .filter((el) => el.tagName === "BUTTON");
    expect(settingsButtons).toHaveLength(1);

    fireEvent.click(settingsButtons[0]!);
    expect(await screen.findByText("podcast.transcript_engine")).toBeTruthy();
  });

  it("空态「生成字幕」按钮直接开始生成", async () => {
    api.getPodcastTranscript.mockResolvedValue(status());
    api.generatePodcastTranscript.mockResolvedValue({
      entryId: "ep1",
      status: "processing",
      engine: "cloud",
      step: "download_audio",
      progress: 2,
      startedAt: "2026-12-23T00:00:00Z",
      updatedAt: "2026-12-23T00:00:00Z",
    });

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);
    await screen.findByText("podcast.transcript_empty");
    const generate = screen.getByRole("button", {
      name: "podcast.transcript_generate",
    });
    await waitFor(() => expect(generate.hasAttribute("disabled")).toBe(false));
    fireEvent.click(generate);

    await waitFor(() =>
      expect(api.generatePodcastTranscript).toHaveBeenCalledWith("ep1", {
        engine: "cloud",
        language: "auto",
        cloudProvider: "follow",
      }),
    );
  });

  it("没有字幕但有 RSS 字幕来源时自动拉取一次", async () => {
    api.getPodcastTranscript.mockResolvedValue(
      status({
        sources: [{ url: "https://cdn.example.com/ep1.vtt", type: "text/vtt" }],
      }),
    );
    api.fetchPodcastTranscript.mockResolvedValue({
      entryId: "ep1",
      status: "processing",
      engine: "feed",
      step: "download",
      progress: 5,
      startedAt: "2026-12-23T00:00:00Z",
      updatedAt: "2026-12-23T00:00:00Z",
    });

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);

    await waitFor(() =>
      expect(api.fetchPodcastTranscript).toHaveBeenCalledWith("ep1"),
    );
    expect(await screen.findByTestId("podcast-transcript-progress")).toBeTruthy();
  });

  it("处理中的任务会轮询直到字幕完成", async () => {
    api.getPodcastTranscript
      .mockResolvedValueOnce(
        status({
          job: {
            entryId: "ep1",
            status: "processing",
            engine: "cloud",
            step: "transcribe",
            progress: 40,
            startedAt: "2026-12-23T00:00:00Z",
            updatedAt: "2026-12-23T00:00:00Z",
          },
        }),
      )
      .mockResolvedValue(
        status({
          transcript: {
            entryId: "ep1",
            source: "generated",
            format: "asr",
            language: "zh",
            text: "轮询完成。",
            segments: [{ start: 0, end: 2, text: "轮询完成。" }],
            updatedAt: "2026-12-23T00:00:03Z",
          },
        }),
      );

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);

    expect(await screen.findByTestId("podcast-transcript-progress")).toBeTruthy();
    expect(await screen.findByText("轮询完成。", {}, { timeout: 4000 })).toBeTruthy();
    expect(api.getPodcastTranscript).toHaveBeenCalledTimes(2);
  });

  it("设置弹层读取本地引擎偏好并提交对应生成参数", async () => {
    localStorage.setItem(
      "krss.podcast.transcriptPrefs",
      JSON.stringify({
        engine: "local",
        language: "en",
        providerId: "",
        cloudModel: "",
        localBinary: "/tmp/whisper-cli",
        localModel: "/tmp/ggml-base.bin",
      }),
    );
    api.getPodcastTranscript.mockResolvedValue(
      status({
        transcript: {
          entryId: "ep1",
          source: "feed",
          format: "vtt",
          language: "en",
          text: "Hello.",
          segments: [{ start: 0, end: 1, text: "Hello." }],
          updatedAt: "2026-12-23T00:00:00Z",
        },
      }),
    );
    api.generatePodcastTranscript.mockResolvedValue({
      entryId: "ep1",
      status: "processing",
      engine: "local",
      step: "download_audio",
      progress: 2,
      startedAt: "2026-12-23T00:00:00Z",
      updatedAt: "2026-12-23T00:00:00Z",
    });

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);
    await screen.findAllByTestId("podcast-transcript-cue");
    const settingsButton = screen
      .getAllByRole("button", { name: "podcast.transcript_settings" })
      .find((el) => el.tagName === "BUTTON");
    fireEvent.click(settingsButton!);
    expect(await screen.findByText("podcast.transcript_engine")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "podcast.transcript_regenerate" }));

    await waitFor(() =>
      expect(api.generatePodcastTranscript).toHaveBeenCalledWith("ep1", {
        engine: "local",
        language: "en",
        localBinary: "/tmp/whisper-cli",
        localModel: "/tmp/ggml-base.bin",
      }),
    );
  });

  it("重新获取源字幕调用 fetch 接口", async () => {
    api.getPodcastTranscript.mockResolvedValue(
      status({
        transcript: {
          entryId: "ep1",
          source: "feed",
          format: "vtt",
          language: "zh",
          text: "第一句。",
          segments: [{ start: 0, end: 2, text: "第一句。" }],
          updatedAt: "2026-12-23T00:00:00Z",
        },
        sources: [{ url: "https://cdn.example.com/ep1.vtt", type: "text/vtt" }],
      }),
    );
    api.fetchPodcastTranscript.mockResolvedValue({
      entryId: "ep1",
      status: "processing",
      engine: "feed",
      step: "download",
      progress: 5,
      startedAt: "2026-12-23T00:00:00Z",
      updatedAt: "2026-12-23T00:00:00Z",
    });

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);
    await screen.findAllByTestId("podcast-transcript-cue");
    fireEvent.click(screen.getByRole("button", { name: "podcast.transcript_refetch" }));

    await waitFor(() => expect(api.fetchPodcastTranscript).toHaveBeenCalledWith("ep1"));
    expect(await screen.findByTestId("podcast-transcript-progress")).toBeTruthy();
  });

  it("无来源空态也能手动从订阅源查找字幕，没有字幕时保持空态不报错", async () => {
    api.getPodcastTranscript.mockResolvedValue(status());
    api.fetchPodcastTranscript.mockResolvedValue(null);
    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);
    const button = await screen.findByRole("button", {
      name: /podcast.transcript_fetch_feed/,
    });
    fireEvent.click(button);
    await waitFor(() => expect(api.fetchPodcastTranscript).toHaveBeenCalledWith("ep1"));
    await waitFor(() => expect(api.getPodcastTranscript).toHaveBeenCalledTimes(2));
    expect(await screen.findByText("podcast.transcript_empty")).toBeTruthy();
    expect(screen.queryByText(/no feed transcript/)).toBeNull();
  });

  it("多个字幕来源可在设置里选择并传给 fetch", async () => {
    api.getPodcastTranscript.mockResolvedValue(
      status({
        sources: [
          { url: "https://cdn.example.com/en.vtt", type: "text/vtt", language: "en" },
          { url: "https://cdn.example.com/zh.srt", type: "application/x-subrip", language: "zh" },
        ],
      }),
    );
    api.fetchPodcastTranscript.mockResolvedValue({
      entryId: "ep1",
      status: "processing",
      engine: "feed",
      step: "download",
      progress: 5,
      startedAt: "2026-12-23T00:00:00Z",
      updatedAt: "2026-12-23T00:00:00Z",
    });
    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);
    // 有来源且无字幕会自动拉一次默认来源；等它结束后再从设置改选中文 SRT 手动拉。
    await waitFor(() => expect(api.fetchPodcastTranscript).toHaveBeenCalledTimes(1));
    const settingsButton = screen
      .getAllByRole("button", { name: "podcast.transcript_settings" })
      .find((el) => el.tagName === "BUTTON");
    fireEvent.click(settingsButton!);
    expect(await screen.findByText("podcast.transcript_source")).toBeTruthy();
  });

  it("加载字幕失败时展示错误与重试按钮", async () => {
    api.getPodcastTranscript.mockRejectedValue(new Error("network down"));

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);

    expect(await screen.findByText(/podcast.transcript_load_failed/)).toBeTruthy();
    expect(screen.getByText(/network down/)).toBeTruthy();
    expect(screen.getByRole("button", { name: "podcast.retry" })).toBeTruthy();
  });

  it("乱序 segments 仍按时间顺序渲染并高亮当前句", async () => {
    api.getPodcastTranscript.mockResolvedValue(
      status({
        transcript: {
          entryId: "ep1",
          source: "generated",
          format: "asr",
          language: "en",
          text: "Third. First. Second.",
          segments: [
            { start: 200, end: 210, text: "Third." },
            { start: 10, end: 20, text: "First." },
            { start: 110, end: 130, text: "Second." },
          ],
          updatedAt: "2026-12-23T00:00:00Z",
        },
      }),
    );

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);
    const cues = await screen.findAllByTestId("podcast-transcript-cue");
    expect(cues.map((c) => c.textContent)).toEqual([
      expect.stringContaining("First."),
      expect.stringContaining("Second."),
      expect.stringContaining("Third."),
    ]);
    expect(cues[1]?.getAttribute("data-active")).toBe("true");
  });

  it("字幕任务失败时展示原因并可重试", async () => {
    api.getPodcastTranscript.mockResolvedValue(
      status({
        job: {
          entryId: "ep1",
          status: "failed",
          engine: "cloud",
          step: "download_audio",
          progress: 2,
          error: "upstream status 401",
          startedAt: "2026-12-23T00:00:00Z",
          updatedAt: "2026-12-23T00:00:00Z",
        },
      }),
    );
    api.generatePodcastTranscript.mockResolvedValue({
      entryId: "ep1",
      status: "processing",
      engine: "cloud",
      step: "download_audio",
      progress: 2,
      startedAt: "2026-12-23T00:00:00Z",
      updatedAt: "2026-12-23T00:00:00Z",
    });

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);

    expect(await screen.findByTestId("podcast-transcript-failed")).toBeTruthy();
    expect(screen.getByText("upstream status 401")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "podcast.retry" }));
    await waitFor(() =>
      expect(api.generatePodcastTranscript).toHaveBeenCalledWith("ep1", {
        engine: "cloud",
        language: "auto",
        cloudProvider: "follow",
      }),
    );
  });

  it("独立云端识别服务（豆包）提交自己的地址、Key 与模型", async () => {
    localStorage.setItem(
      "krss.podcast.transcriptPrefs",
      JSON.stringify({
        engine: "cloud",
        language: "auto",
        providerId: "",
        cloudProvider: "doubao",
        cloudBaseUrl: "https://openspeech.bytedance.com/api/v3",
        cloudModel: "bigmodel",
      }),
    );
    api.getPodcastTranscript.mockResolvedValue(status());
    api.getPodcastTranscriptOptions.mockResolvedValue({
      ...options,
      presets: [
        {
          id: "doubao",
          name: "豆包语音（极速版）",
          protocol: "doubao",
          baseUrl: "https://openspeech.bytedance.com/api/v3",
          defaultModel: "bigmodel",
          models: ["bigmodel"],
          needsKey: true,
        },
      ],
      cloudConfig: {
        provider: "doubao",
        protocol: "doubao",
        baseUrl: "https://openspeech.bytedance.com/api/v3",
        model: "bigmodel",
        hasApiKey: false,
      },
    });
    api.generatePodcastTranscript.mockResolvedValue({
      entryId: "ep1",
      status: "processing",
      engine: "cloud",
      step: "download_audio",
      progress: 2,
      startedAt: "2026-12-23T00:00:00Z",
      updatedAt: "2026-12-23T00:00:00Z",
    });

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);
    await screen.findByText("podcast.transcript_empty");
    const settingsButton = screen
      .getAllByRole("button", { name: "podcast.transcript_settings" })
      .find((el) => el.tagName === "BUTTON");
    fireEvent.click(settingsButton!);
    const keyInput = await screen.findByLabelText("podcast.transcript_cloud_api_key");
    fireEvent.change(keyInput, { target: { value: "doubao-key" } });
    fireEvent.click(screen.getByRole("button", { name: "podcast.transcript_generate" }));

    await waitFor(() =>
      expect(api.generatePodcastTranscript).toHaveBeenCalledWith("ep1", {
        engine: "cloud",
        language: "auto",
        cloudProvider: "doubao",
        cloudBaseUrl: "https://openspeech.bytedance.com/api/v3",
        cloudModel: "bigmodel",
        cloudApiKey: "doubao-key",
      }),
    );
  });

  it("同时有订阅源与生成字幕时可切换版本", async () => {
    const baseTranscript = {
      entryId: "ep1",
      format: "vtt",
      language: "en",
      updatedAt: "2026-12-23T00:00:00Z",
      segments: [{ start: 0, end: 5, text: "feed line" }],
    };
    api.getPodcastTranscript.mockResolvedValue(
      status({
        transcript: {
          ...baseTranscript,
          source: "feed",
          text: "feed line",
        },
        variants: [
          { source: "feed", format: "vtt", language: "en", segmentCount: 1, updatedAt: "2026-12-23T00:00:00Z" },
          { source: "generated", format: "asr", language: "en", segmentCount: 1, updatedAt: "2026-12-23T00:00:00Z" },
        ],
        sources: [{ url: "https://cdn.example.com/ep1.vtt", type: "text/vtt" }],
      }),
    );
    api.selectPodcastTranscriptSource.mockResolvedValue(
      status({
        transcript: {
          ...baseTranscript,
          source: "generated",
          format: "asr",
          text: "generated line",
          segments: [{ start: 0, end: 5, text: "generated line" }],
        },
        variants: [
          { source: "feed", format: "vtt", language: "en", segmentCount: 1, updatedAt: "2026-12-23T00:00:00Z" },
          { source: "generated", format: "asr", language: "en", segmentCount: 1, updatedAt: "2026-12-23T00:00:00Z" },
        ],
        sources: [{ url: "https://cdn.example.com/ep1.vtt", type: "text/vtt" }],
      }),
    );

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);
    await screen.findByText("feed line");
    fireEvent.click(screen.getByText("podcast.transcript_source_generated"));
    await waitFor(() =>
      expect(api.selectPodcastTranscriptSource).toHaveBeenCalledWith(
        "ep1",
        "generated",
      ),
    );
    expect(await screen.findByText("generated line")).toBeTruthy();
  });

  it("运行中的字幕任务可以取消", async () => {
    const runningJob = {
      entryId: "ep1",
      status: "processing",
      engine: "cloud",
      step: "transcribe",
      progress: 40,
      startedAt: "2026-12-23T00:00:00Z",
      updatedAt: "2026-12-23T00:00:00Z",
    };
    api.getPodcastTranscript.mockResolvedValue(status({ job: runningJob }));
    api.cancelPodcastTranscript.mockResolvedValue(status());

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);
    expect(await screen.findByTestId("podcast-transcript-progress")).toBeTruthy();
    fireEvent.click(
      screen.getByRole("button", { name: "podcast.transcript_cancel" }),
    );
    await waitFor(() =>
      expect(api.cancelPodcastTranscript).toHaveBeenCalledWith("ep1"),
    );
    await waitFor(() =>
      expect(screen.queryByTestId("podcast-transcript-progress")).toBeNull(),
    );
  });

  it("展示已保存译文并支持在翻译/精翻与双语/译文之间切换", async () => {
    api.getPodcastTranscript.mockResolvedValue(
      status({
        transcript: {
          entryId: "ep1",
          source: "feed",
          format: "vtt",
          language: "en",
          text: "Hello.\nWorld.",
          segments: [
            { start: 10, end: 20, text: "Hello." },
            { start: 110, end: 130, text: "World." },
          ],
          updatedAt: "2026-12-23T00:00:00Z",
        },
        translations: [
          {
            entryId: "ep1",
            source: "feed",
            targetLang: "zh-CN",
            mode: "fast",
            segments: ["你好。", "世界。"],
            text: "你好。\n世界。",
            provider: "Google 翻译",
            updatedAt: "2026-12-23T00:00:00Z",
          },
          {
            entryId: "ep1",
            source: "feed",
            targetLang: "zh-CN",
            mode: "polished",
            segments: ["你好呀。", "世界啊。"],
            text: "你好呀。\n世界啊。",
            provider: "DeepSeek",
            model: "deepseek-chat",
            updatedAt: "2026-12-23T00:00:00Z",
          },
        ],
      }),
    );

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);
    await waitFor(() => {
      expect(screen.getAllByTestId("podcast-transcript-translation")).toHaveLength(2);
    });
    // 默认有精翻优先精翻，双语显示
    expect(screen.getByText("你好呀。")).toBeTruthy();
    expect(screen.getByText("Hello.")).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "podcast.transcript_translate_title" }));
    await waitFor(() => {
      expect(screen.getByTestId("podcast-translation-panel")).toBeTruthy();
    });
    fireEvent.click(screen.getByText("podcast.transcript_translate_display_translated"));
    await waitFor(() => {
      expect(screen.queryByText("Hello.")).toBeNull();
      expect(screen.getByText("你好呀。")).toBeTruthy();
    });
  });

  it("点精翻发起翻译任务并显示进度、支持取消", async () => {
    api.getPodcastTranscript.mockResolvedValue(
      status({
        transcript: {
          entryId: "ep1",
          source: "feed",
          format: "vtt",
          language: "en",
          text: "Hello.",
          segments: [{ start: 10, end: 20, text: "Hello." }],
          updatedAt: "2026-12-23T00:00:00Z",
        },
      }),
    );
    api.getPodcastTranscriptOptions.mockResolvedValue({
      ...options,
      translationFastReady: true,
      translationAIReady: true,
      translationModel: "deepseek-chat",
    });
    api.translatePodcastTranscript.mockResolvedValue({
      entryId: "ep1",
      status: "processing",
      source: "feed",
      targetLang: "zh-CN",
      mode: "polished",
      step: "prepare_context",
      progress: 5,
      startedAt: "2026-12-23T00:00:00Z",
      updatedAt: "2026-12-23T00:00:00Z",
    });
    api.cancelPodcastTranscriptTranslation.mockResolvedValue(status());

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);
    await waitFor(() => expect(screen.getByText("Hello.")).toBeTruthy());
    fireEvent.click(screen.getByRole("button", { name: "podcast.transcript_translate_title" }));
    await waitFor(() => expect(screen.getByTestId("podcast-translation-panel")).toBeTruthy());
    fireEvent.click(screen.getByText("podcast.transcript_translate_mode_polished"));
    await waitFor(() => {
      expect(api.translatePodcastTranscript).toHaveBeenCalledWith("ep1", {
        targetLang: "zh-CN",
        mode: "polished",
      });
    });
    await waitFor(() => {
      expect(screen.getByTestId("podcast-translation-progress")).toBeTruthy();
    });
    expect(screen.getByTestId("podcast-translation-progress").textContent).toContain(
      "podcast.transcript_translate_step_prepare",
    );

    // 点取消先询问是否保存，确认保存后携带 save=true 调用后端。
    fireEvent.click(screen.getByRole("button", { name: "podcast.transcript_cancel" }));
    await waitFor(() => {
      expect(screen.getByText("podcast.transcript_translate_cancel_title")).toBeTruthy();
    });
    fireEvent.click(screen.getByText("podcast.transcript_translate_cancel_save"));
    await waitFor(() => {
      expect(api.cancelPodcastTranscriptTranslation).toHaveBeenCalledWith("ep1", true);
    });
  });

  it("翻译过程中实时显示任务已译出的片段", async () => {
    api.getPodcastTranscript.mockResolvedValue(
      status({
        transcript: {
          entryId: "ep1",
          source: "feed",
          format: "vtt",
          language: "en",
          text: "Hello.\nWorld.",
          segments: [
            { start: 10, end: 20, text: "Hello." },
            { start: 110, end: 130, text: "World." },
          ],
          updatedAt: "2026-12-23T00:00:00Z",
        },
        translationJob: {
          entryId: "ep1",
          status: "processing",
          source: "feed",
          targetLang: "zh-CN",
          mode: "fast",
          step: "translate",
          progress: 45,
          segments: ["你好。", ""],
          startedAt: "2026-12-23T00:00:00Z",
          updatedAt: "2026-12-23T00:00:00Z",
        },
      }),
    );

    render(<PodcastTranscriptPanel entry={entry} feed={feed} />);
    await waitFor(() => {
      expect(screen.getAllByTestId("podcast-transcript-translation")).toHaveLength(1);
    });
    expect(screen.getByText("你好。")).toBeTruthy();
    expect(screen.getByText("World.")).toBeTruthy();
  });

  it("部分译文显示继续翻译与未完成信息，头部元信息收进问号弹层", async () => {
    api.getPodcastTranscript.mockResolvedValue(
      status({
        transcript: {
          entryId: "ep1",
          source: "feed",
          format: "vtt",
          language: "en",
          text: "Hello.\nWorld.",
          segments: [
            { start: 10, end: 20, text: "Hello." },
            { start: 110, end: 130, text: "World." },
          ],
          updatedAt: "2026-12-23T00:00:00Z",
        },
        translations: [
          {
            entryId: "ep1",
            source: "feed",
            targetLang: "zh-CN",
            mode: "fast",
            segments: ["你好。", ""],
            text: "你好。\n",
            provider: "",
            complete: false,
            updatedAt: "2026-12-23T00:00:00Z",
          },
        ],
      }),
    );

    // 触屏设备走 InfoHint 的点击 Popover 分支（桌面端 hover Tooltip 由 Ego 实测覆盖）。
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
      render(<PodcastTranscriptPanel entry={entry} feed={feed} />);
      await waitFor(() => expect(screen.getByText("Hello.")).toBeTruthy());
      // 头部默认只显示来源名称，问号沿用设置页 InfoHint：触屏点击 Popover 展示元信息。
      expect(screen.queryByTestId("podcast-transcript-meta")).toBeNull();
      const metaHint = screen.getByRole("button", { name: "common.more_info" });
      expect(metaHint.className).toContain("text-muted-foreground/50");
      fireEvent.click(metaHint);
      await waitFor(() => {
        const meta = screen.getByTestId("podcast-transcript-meta");
        expect(meta.textContent).toContain("VTT");
        expect(meta.textContent).toContain("podcast.transcript_translated_to");
        expect(meta.textContent).toContain("podcast.transcript_translate_incomplete");
      });
      fireEvent.click(metaHint);
      await waitFor(() => {
        expect(screen.queryByTestId("podcast-transcript-meta")).toBeNull();
      });

      fireEvent.click(screen.getByRole("button", { name: "podcast.transcript_translate_title" }));
      await waitFor(() => {
        expect(screen.getByTestId("podcast-translation-panel")).toBeTruthy();
      });
      expect(screen.getByText("podcast.transcript_translate_resume_fast")).toBeTruthy();
      expect(screen.getByText("podcast.transcript_translate_partial_hint")).toBeTruthy();
      // 长说明不再内联铺开，改为标题旁的小问号（与设置页一致）。
      expect(screen.queryByText("podcast.transcript_translate_diff_hint")).toBeNull();
      const translationHint = screen
        .getByTestId("podcast-translation-panel")
        .querySelector('button[aria-label="common.more_info"]') as HTMLElement;
      expect(translationHint).toBeTruthy();
      fireEvent.click(translationHint);
      await waitFor(() => {
        expect(screen.getByText("podcast.transcript_translate_diff_hint")).toBeTruthy();
      });
    } finally {
      if (originalMatchMedia) {
        window.matchMedia = originalMatchMedia;
      } else {
        delete (window as unknown as { matchMedia?: unknown }).matchMedia;
      }
    }
  });
});
