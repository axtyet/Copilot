import { describe, it, expect } from "vitest";

import {
  REALTIME_MAX_SPEECH_RATE,
  REALTIME_SPEECH_RATES,
  SPEECH_RATES,
  SPEECH_RATE_OPTIONS,
  normalizeSpeechRateForRoute,
  speechRatesForRoute,
} from "@/lib/speech/rate";

describe("speechRatesForRoute", () => {
  it("Realtime 路径可选语速不超过 1.5×，与后端上限一致", () => {
    expect(REALTIME_MAX_SPEECH_RATE).toBe(1.5);
    expect(REALTIME_SPEECH_RATES).toEqual([0.5, 0.75, 1, 1.25, 1.5]);
    expect(REALTIME_SPEECH_RATES).not.toContain(1.75);
    expect(REALTIME_SPEECH_RATES).not.toContain(2);
    expect(speechRatesForRoute(true)).toEqual([0.5, 0.75, 1, 1.25, 1.5]);
  });

  it("非 Realtime 路径保持原有全量语速选项", () => {
    expect(speechRatesForRoute(false)).toEqual([...SPEECH_RATES]);
    expect(speechRatesForRoute(false)).toContain(1.75);
    expect(speechRatesForRoute(false)).toContain(2);
    expect(SPEECH_RATE_OPTIONS).toEqual([
      "0.5",
      "0.75",
      "1",
      "1.25",
      "1.5",
      "1.75",
      "2",
    ]);
  });
});

describe("normalizeSpeechRateForRoute", () => {
  it("Realtime 路径下历史保存的 1.75/2 对齐到 1.5，区间内保持不变", () => {
    expect(normalizeSpeechRateForRoute(2, true)).toBe(1.5);
    expect(normalizeSpeechRateForRoute(1.75, true)).toBe(1.5);
    expect(normalizeSpeechRateForRoute(1.5, true)).toBe(1.5);
    expect(normalizeSpeechRateForRoute(1.25, true)).toBe(1.25);
    expect(normalizeSpeechRateForRoute(0.5, true)).toBe(0.5);
  });

  it("非 Realtime 路径不改写用户语速", () => {
    expect(normalizeSpeechRateForRoute(2, false)).toBe(2);
    expect(normalizeSpeechRateForRoute(1.75, false)).toBe(1.75);
  });
});