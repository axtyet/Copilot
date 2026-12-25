import { describe, expect, it } from "vitest";
import type { Entry } from "@/types/api";
import {
  episodeDownloadFilename,
  episodeFileExtension,
} from "./podcast-download";

function entry(patch: Partial<Entry>): Entry {
  return {
    id: "1",
    feedId: "f1",
    title: "测试节目",
    ...patch,
  } as Entry;
}

describe("episodeFileExtension", () => {
  it("按 MIME 类型判断扩展名", () => {
    expect(episodeFileExtension("audio/mpeg", "https://cdn/x")).toBe(".mp3");
    expect(episodeFileExtension("audio/mp4", "https://cdn/x")).toBe(".m4a");
    expect(episodeFileExtension("audio/aac", "https://cdn/x")).toBe(".aac");
    expect(episodeFileExtension("audio/ogg", "https://cdn/x")).toBe(".ogg");
    expect(episodeFileExtension("audio/flac", "https://cdn/x")).toBe(".flac");
  });

  it("MIME 缺失时按 URL 后缀兜底", () => {
    expect(episodeFileExtension(undefined, "https://cdn/ep.m4a?x=1")).toBe(
      ".m4a",
    );
    expect(episodeFileExtension(undefined, "https://cdn/ep")).toBe(".mp3");
  });
});

describe("episodeDownloadFilename", () => {
  it("清洗非法字符并保留扩展名", () => {
    expect(
      episodeDownloadFilename(
        entry({
          title: '第 1 期：A/B? "测试" ',
          enclosureType: "audio/mpeg",
        }),
      ),
    ).toBe("第 1 期 A B 测试.mp3");
  });

  it("空标题有兜底文件名", () => {
    expect(
      episodeDownloadFilename(entry({ title: "  ", enclosureType: "audio/mp4" })),
    ).toBe("podcast.m4a");
  });
});
