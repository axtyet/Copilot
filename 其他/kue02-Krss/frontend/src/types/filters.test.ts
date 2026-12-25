import { describe, expect, it } from "vitest";
import {
  FILTER_CONDITION_FIELDS,
  FILTER_CONDITION_OPERATORS,
} from "./filters";

// 过滤编辑器「AI 质量」维度：字段与操作符必须在白名单里，否则下拉选不到、保存也会被后端拒。
describe("filter AI 质量维度字段与操作符", () => {
  it("字段白名单含四个 AI 质量字段", () => {
    for (const field of [
      "ai_quality_score",
      "ai_category",
      "ai_is_ad",
      "ai_is_clickbait",
    ]) {
      expect(FILTER_CONDITION_FIELDS).toContain(field);
    }
  });

  it("操作符白名单含数值比较符", () => {
    for (const op of ["gt", "gte", "lt", "lte", "eq"]) {
      expect(FILTER_CONDITION_OPERATORS).toContain(op);
    }
  });

  it("exact 仍在白名单（分类/布尔用它）", () => {
    expect(FILTER_CONDITION_OPERATORS).toContain("exact");
  });
});
