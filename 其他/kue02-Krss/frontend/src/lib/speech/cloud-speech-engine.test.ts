import { afterEach, describe, expect, it, vi } from "vitest";
import { LS_KEYS } from "@/lib/settings-storage";
import {
  buildTtsRequestBody,
  createCloudSpeechEngine,
} from "./cloud-speech-engine";

/** 让 fetch → blob → audio 的串行 Promise 全部落定。 */
const flush = () => new Promise<void>((resolve) => setTimeout(resolve, 0));

afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

interface FakeAudio {
  play: ReturnType<typeof vi.fn>;
  pause: ReturnType<typeof vi.fn>;
  src: string;
  playbackRate: number;
  duration: number;
  currentTime: number;
  onplay: (() => void) | null;
  onended: (() => void) | null;
  ontimeupdate: (() => void) | null;
  onerror: (() => void) | null;
}

function makeFakeAudio(): FakeAudio {
  const audio: FakeAudio = {
    play: vi.fn(),
    pause: vi.fn(),
    src: "",
    playbackRate: 1,
    duration: 1,
    currentTime: 0,
    onplay: null,
    onended: null,
    ontimeupdate: null,
    onerror: null,
  };
  // 模拟真实浏览器：play() 成功后触发 onplay。
  audio.play.mockImplementation(() => {
    audio.onplay?.();
    return Promise.resolve();
  });
  return audio;
}

function stubUrl(): { createObjectURL: ReturnType<typeof vi.fn>; revokeObjectURL: ReturnType<typeof vi.fn> } {
  const createObjectURL = vi.fn(() => "blob:mock");
  const revokeObjectURL = vi.fn();
  vi.stubGlobal("URL", { createObjectURL, revokeObjectURL });
  return { createObjectURL, revokeObjectURL };
}

describe("buildTtsRequestBody", () => {
  it("默认只带 text + format=mp3，省略所有可选字段", () => {
    expect(buildTtsRequestBody("hi", {})).toEqual({
      text: "hi",
      format: "mp3",
    });
  });

  it("有值的 voice/model/speed/format 全部带上", () => {
    expect(
      buildTtsRequestBody("hi", {
        voice: "alloy",
        model: "tts-1",
        speed: 1.5,
        format: "opus",
      }),
    ).toEqual({
      text: "hi",
      format: "opus",
      voice: "alloy",
      model: "tts-1",
      speed: 1.5,
    });
  });

  it("空串的 voice/model 视为未设置（跟随 AI）", () => {
    const body = buildTtsRequestBody("hi", { voice: "", model: "" });
    expect(body).not.toHaveProperty("voice");
    expect(body).not.toHaveProperty("model");
  });

  it("指定服务商时带上 provider，空串则省略", () => {
    expect(
      buildTtsRequestBody("hi", { provider: "tts-only" }).provider,
    ).toBe("tts-only");
    expect(buildTtsRequestBody("hi", { provider: "" })).not.toHaveProperty(
      "provider",
    );
  });
});

describe("createCloudSpeechEngine", () => {
  it("成功路径：请求 /api/tts、触发 onStart、音频结束触发 onEnd", async () => {
    stubUrl();
    const audio = makeFakeAudio();
    const fetchImpl = vi.fn(async (_url: string, _init?: RequestInit) => ({
      ok: true,
      status: 200,
      blob: async () => new Blob(["a"]),
    }));
    const engine = createCloudSpeechEngine(
      {},
      {
        fetchImpl: fetchImpl as unknown as typeof fetch,
        createAudio: () => audio as unknown as HTMLAudioElement,
      },
    );

    const onStart = vi.fn();
    const onBoundary = vi.fn();
    const onEnd = vi.fn();
    const onError = vi.fn();

    engine.speak(
      "hi",
      { rate: 1 },
      { onStart, onBoundary, onEnd, onError },
    );
    await flush();

    expect(fetchImpl).toHaveBeenCalledWith(
      "/api/tts",
      expect.objectContaining({ method: "POST" }),
    );
    const init = fetchImpl.mock.calls[0]?.[1] as RequestInit;
    expect(JSON.parse(String(init.body))).toMatchObject({
      text: "hi",
      format: "mp3",
    });
    expect(audio.src).toBe("blob:mock");
    expect(onStart).toHaveBeenCalledTimes(1);
    expect(onError).not.toHaveBeenCalled();

    audio.onended?.();
    expect(onEnd).toHaveBeenCalledTimes(1);
  });

  it("请求失败（501）触发 onError", async () => {
    stubUrl();
    const audio = makeFakeAudio();
    const fetchImpl = vi.fn(async (_url: string, _init?: RequestInit) => ({
      ok: false,
      status: 501,
      blob: async () => new Blob(["a"]),
    }));
    const engine = createCloudSpeechEngine(
      {},
      {
        fetchImpl: fetchImpl as unknown as typeof fetch,
        createAudio: () => audio as unknown as HTMLAudioElement,
      },
    );

    const onError = vi.fn();
    engine.speak(
      "hi",
      { rate: 1 },
      { onStart: vi.fn(), onBoundary: vi.fn(), onEnd: vi.fn(), onError },
    );
    await flush();

    expect(onError).toHaveBeenCalled();
  });
  it("有登录态时带上 Authorization: Bearer，且 URL 走 apiUrl（默认 /api/tts）", async () => {
    stubUrl();
    window.localStorage.setItem(LS_KEYS.authToken.key, "tok-42");
    const audio = makeFakeAudio();
    const fetchImpl = vi.fn(async (_url: string, _init?: RequestInit) => ({
      ok: true,
      status: 200,
      blob: async () => new Blob(["a"]),
    }));
    const engine = createCloudSpeechEngine(
      {},
      {
        fetchImpl: fetchImpl as unknown as typeof fetch,
        createAudio: () => audio as unknown as HTMLAudioElement,
      },
    );
    engine.speak("hi", { rate: 1 }, {
      onStart: vi.fn(), onBoundary: vi.fn(), onEnd: vi.fn(), onError: vi.fn(),
    });
    await flush();
    const init = fetchImpl.mock.calls[0]?.[1] as RequestInit;
    const headers = init.headers as Record<string, string>;
    expect(headers.Authorization).toBe("Bearer tok-42");
    window.localStorage.removeItem(LS_KEYS.authToken.key);
  });

  it("再次 speak 会先暂停上一段音频，避免叠放", async () => {
    stubUrl();
    const audio = makeFakeAudio();
    const fetchImpl = vi.fn(async (_url: string, _init?: RequestInit) => ({
      ok: true,
      status: 200,
      blob: async () => new Blob(["a"]),
    }));
    const engine = createCloudSpeechEngine(
      {},
      {
        fetchImpl: fetchImpl as unknown as typeof fetch,
        createAudio: () => audio as unknown as HTMLAudioElement,
      },
    );
    engine.speak("第一段", { rate: 1 }, {
      onStart: vi.fn(), onBoundary: vi.fn(), onEnd: vi.fn(), onError: vi.fn(),
    });
    await flush();
    audio.pause.mockClear();
    engine.speak("第二段", { rate: 1 }, {
      onStart: vi.fn(), onBoundary: vi.fn(), onEnd: vi.fn(), onError: vi.fn(),
    });
    expect(audio.pause).toHaveBeenCalled();
  });

});
