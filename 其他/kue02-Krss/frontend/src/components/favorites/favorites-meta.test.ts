import { describe, expect, it } from "vitest";
import {
  isPluginFavoriteSource,
  pluginFavoriteSourceId,
} from "./favorites-meta";

describe("favorites-meta 插件来源判定", () => {
  it("内置来源不当作插件来源", () => {
    expect(isPluginFavoriteSource("bilibili")).toBe(false);
    expect(isPluginFavoriteSource("zhihu")).toBe(false);
    expect(isPluginFavoriteSource("x")).toBe(false);
  });

  it("以后端下发 pluginId 为准，支持 pluginId 自身含点号", () => {
    expect(isPluginFavoriteSource("com.example.plugin.favorites", "com.example.plugin")).toBe(true);
    expect(pluginFavoriteSourceId("com.example.plugin.favorites", "com.example.plugin")).toBe("com.example.plugin");
  });

  it("旧响应回退按最后一个点切分，任意未知无点来源不误判为插件", () => {
    expect(isPluginFavoriteSource("unknown-source")).toBe(false);
    expect(isPluginFavoriteSource("com.example.plugin.favorites")).toBe(true);
    expect(pluginFavoriteSourceId("com.example.plugin.favorites")).toBe("com.example.plugin");
  });
});
