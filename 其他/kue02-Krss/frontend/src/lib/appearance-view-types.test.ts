import { describe, expect, it } from "vitest";
import {
  DEFAULT_APPEARANCE_VIEW_TYPES,
  contentTypesFromViewTypes,
  normalizeAppearanceViewTypes,
} from "./appearance-view-types";

describe("appearance-view-types", () => {
  it("默认顺序为推荐、六种内容类型、全部、收藏", () => {
    expect(DEFAULT_APPEARANCE_VIEW_TYPES).toEqual([
      "recommended",
      "article",
      "social",
      "picture",
      "video",
      "podcast",
      "notification",
      "allview",
      "favorites",
    ]);
    expect(normalizeAppearanceViewTypes(undefined)).toEqual(
      DEFAULT_APPEARANCE_VIEW_TYPES,
    );
  });

  it("保留配置的顺序并过滤非法/重复项；用户隐藏收藏/推荐后不会被补回", () => {
    expect(
      normalizeAppearanceViewTypes([
        "favorites",
        "article",
        "favorites",
        "bogus",
        "video",
        "recommended",
      ]),
    ).toEqual(["favorites", "article", "video", "recommended"]);
    expect(normalizeAppearanceViewTypes(["article", "social"])).toEqual([
      "article",
      "social",
    ]);
  });

  it("拆出内容类型时排除收藏、推荐与全部（混排/聚合视图不是订阅类型）", () => {
    expect(
      contentTypesFromViewTypes([
        "favorites",
        "recommended",
        "allview",
        "social",
        "video",
      ]),
    ).toEqual(["social", "video"]);
  });
});
