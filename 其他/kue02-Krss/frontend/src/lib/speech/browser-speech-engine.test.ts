import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { createBrowserSpeechEngine } from "./browser-speech-engine";

class FakeUtterance {
  text: string;
  rate = 1;
  lang = "";
  voice: SpeechSynthesisVoice | null = null;
  onstart: (() => void) | null = null;
  onboundary: ((e: SpeechSynthesisEvent) => void) | null = null;
  onend: (() => void) | null = null;
  onerror: ((e: SpeechSynthesisErrorEvent) => void) | null = null;
  constructor(text: string) {
    this.text = text;
  }
}

const voice = { voiceURI: "zh-voice", name: "中文", lang: "zh-CN" } as SpeechSynthesisVoice;

function installSynth(overrides: Partial<SpeechSynthesis> = {}) {
  const speak = vi.fn();
  const cancel = vi.fn();
  const resume = vi.fn();
  const synth = {
    speaking: false,
    pending: false,
    paused: false,
    speak,
    cancel,
    resume,
    pause: vi.fn(),
    getVoices: () => [voice],
    ...overrides,
  } as unknown as SpeechSynthesis;
  Object.defineProperty(window, "speechSynthesis", { value: synth, configurable: true });
  vi.stubGlobal("SpeechSynthesisUtterance", FakeUtterance);
  document.documentElement.lang = "zh-CN";
  return { synth, speak, cancel, resume };
}

describe("createBrowserSpeechEngine", () => {
  beforeEach(() => {
    vi.restoreAllMocks();
  });
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("空闲时立刻 speak，并补齐 lang 与中文音色（移动端不设 lang 会无声）", () => {
    const { speak, cancel } = installSynth();
    const engine = createBrowserSpeechEngine();
    engine.speak("你好", { rate: 1.1, voiceURI: "不存在的音色" }, {
      onStart: vi.fn(), onBoundary: vi.fn(), onEnd: vi.fn(), onError: vi.fn(),
    });
    expect(cancel).not.toHaveBeenCalled();
    expect(speak).toHaveBeenCalledTimes(1);
    const firstCall = speak.mock.calls[0];
    expect(firstCall).toBeDefined();
    const utterance = firstCall![0] as FakeUtterance;
    expect(utterance.lang).toBe("zh-CN");
    expect(utterance.voice).toBe(voice);
    expect(utterance.rate).toBe(1.1);
  });

  it("正在播放时先 cancel 再延后一句，避免 iOS 同 tick cancel+speak 丢声音", () => {
    vi.useFakeTimers();
    const { speak, cancel } = installSynth({ speaking: true } as Partial<SpeechSynthesis>);
    const engine = createBrowserSpeechEngine();
    engine.speak("第二段", { rate: 1 }, {
      onStart: vi.fn(), onBoundary: vi.fn(), onEnd: vi.fn(), onError: vi.fn(),
    });
    expect(cancel).toHaveBeenCalledTimes(1);
    expect(speak).not.toHaveBeenCalled();
    vi.advanceTimersByTime(100);
    expect(speak).toHaveBeenCalledTimes(1);
    vi.useRealTimers();
  });
});
