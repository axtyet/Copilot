import { describe, it, expect } from "vitest";

import {
	isOpenAIOfficialHost,
	defaultTTSModelForBaseUrl,
	isRealtimeModel,
	usesRealtimeTTS,
	REALTIME_DEFAULT_MODEL,
	LEGACY_SPEECH_DEFAULT_MODEL,
} from "@/lib/speech/tts-defaults";

describe("isOpenAIOfficialHost", () => {
	it("识别 api.openai.com（含路径/端口）", () => {
		expect(isOpenAIOfficialHost("https://api.openai.com/v1")).toBe(true);
		expect(isOpenAIOfficialHost("https://api.openai.com")).toBe(true);
		expect(isOpenAIOfficialHost("http://api.openai.com/v1")).toBe(true);
	});

	it("兼容服务与空值不算官方端点", () => {
		expect(isOpenAIOfficialHost("https://api.example.com/v1")).toBe(false);
		expect(isOpenAIOfficialHost("https://openai.example.com")).toBe(false);
		expect(isOpenAIOfficialHost("")).toBe(false);
		expect(isOpenAIOfficialHost(null)).toBe(false);
		expect(isOpenAIOfficialHost(undefined)).toBe(false);
		expect(isOpenAIOfficialHost("not-a-url")).toBe(false);
	});
});

describe("defaultTTSModelForBaseUrl", () => {
	it("官方端点缺省 Realtime 模型", () => {
		expect(defaultTTSModelForBaseUrl("https://api.openai.com/v1")).toBe(
			REALTIME_DEFAULT_MODEL,
		);
	});

	it("兼容服务缺省 tts-1", () => {
		expect(defaultTTSModelForBaseUrl("https://api.example.com/v1")).toBe(
			LEGACY_SPEECH_DEFAULT_MODEL,
		);
	});

	it("空值回落 tts-1", () => {
		expect(defaultTTSModelForBaseUrl("")).toBe(LEGACY_SPEECH_DEFAULT_MODEL);
		expect(defaultTTSModelForBaseUrl(null)).toBe(LEGACY_SPEECH_DEFAULT_MODEL);
	});
});

describe("isRealtimeModel", () => {
	it("识别 gpt-realtime 前缀（大小写不敏感）", () => {
		expect(isRealtimeModel("gpt-realtime-2.1-mini")).toBe(true);
		expect(isRealtimeModel(" GPT-REALTIME ")).toBe(true);
		expect(isRealtimeModel("tts-1")).toBe(false);
		expect(isRealtimeModel("")).toBe(false);
		expect(isRealtimeModel(null)).toBe(false);
	});
});

describe("usesRealtimeTTS", () => {
	it("官方端点：留空/旧模型/显式 Realtime 模型都走 Realtime", () => {
		expect(usesRealtimeTTS("https://api.openai.com/v1", "")).toBe(true);
		expect(usesRealtimeTTS("https://api.openai.com/v1", "tts-1")).toBe(true);
		expect(usesRealtimeTTS("https://api.openai.com/v1", "tts-1-hd")).toBe(true);
		expect(usesRealtimeTTS("https://api.openai.com/v1", "gpt-4o-mini-tts")).toBe(
			true,
		);
		expect(
			usesRealtimeTTS("https://api.openai.com/v1", "gpt-4o-mini-tts-2025-12-15"),
		).toBe(true);
		expect(
			usesRealtimeTTS("https://api.openai.com/v1", "GPT-4O-MINI-TTS"),
		).toBe(true);
		expect(
			usesRealtimeTTS("https://api.openai.com", "gpt-realtime-2.1-mini"),
		).toBe(true);
	});

	it("官方端点显式自定义模型仍走 /audio/speech（与后端 RouteTTS 一致）", () => {
		expect(
			usesRealtimeTTS("https://api.openai.com/v1", "tts-1-hd-custom"),
		).toBe(false);
	});

	it("兼容服务：默认与旧模型走 /audio/speech，显式 gpt-realtime 走 Realtime", () => {
		expect(usesRealtimeTTS("https://api.example.com/v1", "")).toBe(false);
		expect(usesRealtimeTTS("https://api.example.com/v1", "tts-1")).toBe(false);
		expect(usesRealtimeTTS("https://api.example.com/v1", "tts-1-hd")).toBe(
			false,
		);
		expect(
			usesRealtimeTTS("https://api.example.com/v1", "gpt-realtime-2.1-mini"),
		).toBe(true);
		expect(
			usesRealtimeTTS("https://api.example.com/v1", "GPT-REALTIME"),
		).toBe(true);
	});

	it("空地址不误判为 Realtime", () => {
		expect(usesRealtimeTTS("", "")).toBe(false);
		expect(usesRealtimeTTS(null, null)).toBe(false);
		expect(usesRealtimeTTS(undefined, "tts-1")).toBe(false);
	});
});
