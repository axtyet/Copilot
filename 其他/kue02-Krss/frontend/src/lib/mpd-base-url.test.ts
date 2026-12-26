import { describe, expect, it } from "vitest";
import { resolveMpdBaseUrls } from "./mpd-base-url";

const ORIGIN = "http://localhost:15292";

describe("resolveMpdBaseUrls", () => {
  it("相对路径（/api/...）补上当前 origin", () => {
    const mpd = `<MPD><BaseURL>/api/proxy/image/abc</BaseURL></MPD>`;
    expect(resolveMpdBaseUrls(mpd, ORIGIN)).toBe(
      `<MPD><BaseURL>http://localhost:15292/api/proxy/image/abc</BaseURL></MPD>`,
    );
  });

  it("不带前导斜杠的相对路径补 origin 与分隔斜杠", () => {
    const mpd = `<MPD><BaseURL>api/proxy/image/abc</BaseURL></MPD>`;
    expect(resolveMpdBaseUrls(mpd, ORIGIN)).toBe(
      `<MPD><BaseURL>http://localhost:15292/api/proxy/image/abc</BaseURL></MPD>`,
    );
  });

  it("已是 http(s) 绝对地址保持原样，不二次拼 origin", () => {
    const mpd = `<MPD><BaseURL>https://cdn.example.com/v.mp4</BaseURL></MPD>`;
    expect(resolveMpdBaseUrls(mpd, ORIGIN)).toBe(mpd);
  });

  it("协议相对地址 //host/... 保持原样", () => {
    const mpd = `<MPD><BaseURL>//cdn.example.com/v.mp4</BaseURL></MPD>`;
    expect(resolveMpdBaseUrls(mpd, ORIGIN)).toBe(mpd);
  });

  it("多个 BaseURL 各自处理，保留原始空白与内部内容", () => {
    const mpd =
      `<MPD>` +
      `<BaseURL>/api/proxy/video</BaseURL>` +
      `<BaseURL>https://cdn.example.com/audio</BaseURL>` +
      `</MPD>`;
    expect(resolveMpdBaseUrls(mpd, ORIGIN)).toBe(
      `<MPD>` +
        `<BaseURL>http://localhost:15292/api/proxy/video</BaseURL>` +
        `<BaseURL>https://cdn.example.com/audio</BaseURL>` +
        `</MPD>`,
    );
  });

  it("空 BaseURL 保持原样", () => {
    const mpd = `<MPD><BaseURL> </BaseURL></MPD>`;
    expect(resolveMpdBaseUrls(mpd, ORIGIN)).toBe(mpd);
  });
});
