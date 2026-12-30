import { describe, expect, it } from "vitest";
import type { RefreshFeedResult } from "@/api";
import { buildRefreshReport } from "@/stores/refresh-report-store";
import { describeRefreshFeedback } from "./useRefreshReportWatcher";

function result(partial: Partial<RefreshFeedResult>): RefreshFeedResult {
  return { feedId: "f", title: "Feed", new: 0, updated: 0, ...partial };
}

describe("describeRefreshFeedback", () => {
  it("有失败时优先报失败数，即使同时有新增", () => {
    const feedback = describeRefreshFeedback(
      buildRefreshReport([
        result({ new: 3 }),
        result({ error: "timeout" }),
        result({ error: "403" }),
      ]),
    );
    expect(feedback).toEqual({ kind: "failed", count: 3, failures: 2 });
  });

  it("有新增时报 created 且计数为新条数", () => {
    const feedback = describeRefreshFeedback(
      buildRefreshReport([result({ new: 4, updated: 9 })]),
    );
    expect(feedback).toEqual({ kind: "created", count: 4, failures: 0 });
  });

  it("只有更新时报 updated 且计数为新增 + 更新总数", () => {
    const feedback = describeRefreshFeedback(
      buildRefreshReport([result({ updated: 5 }), result({ updated: 2 })]),
    );
    expect(feedback).toEqual({ kind: "updated", count: 7, failures: 0 });
  });

  it("没有变化时报 done", () => {
    const feedback = describeRefreshFeedback(buildRefreshReport([result({})]));
    expect(feedback).toEqual({ kind: "done", count: 0, failures: 0 });
  });
});
