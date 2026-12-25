import { describe, expect, it } from "vitest";
import {
  countLoadedEntries,
  countLoadedEntriesMatchingFilter,
  flattenUniqueEntries,
} from "./entry-pagination";
import type { EntryListResponse } from "@/types/api";

function makePage(
  ids: string[],
  overrides: Partial<{ read: boolean; starred: boolean }> = {},
): Pick<EntryListResponse, "entries"> {
  return {
    entries: ids.map((id) => ({
      id,
      feedId: "feed-1",
      title: `Entry ${id}`,
      read: false,
      starred: false,
      muted: false,
      createdAt: "2024-01-01T00:00:00Z",
      updatedAt: "2024-01-01T00:00:00Z",
      ...overrides,
    })),
  };
}

describe("entry pagination helpers", () => {
  it("should count entries using the actual loaded page sizes", () => {
    const pages = [
      makePage(["1", "2", "3"]),
      makePage(["4"]),
      makePage(["5", "6"]),
    ];

    expect(countLoadedEntries(pages)).toBe(6);
  });

  it("should flatten pages while removing duplicate entries by id", () => {
    const pages = [
      makePage(["1", "2", "3"]),
      makePage(["3", "4"]),
      makePage(["4", "5"]),
    ];

    expect(flattenUniqueEntries(pages).map((entry) => entry.id)).toEqual([
      "1",
      "2",
      "3",
      "4",
      "5",
    ]);
  });

  it("should return an empty array when no pages exist", () => {
    expect(flattenUniqueEntries(undefined)).toEqual([]);
  });
});

describe("countLoadedEntriesMatchingFilter", () => {
  it("counts all unique loaded entries when there is no server-side flag filter", () => {
    const pages = [
      makePage(["1", "2"]),
      makePage(["2", "3"], { read: true, starred: true }),
    ];

    expect(countLoadedEntriesMatchingFilter(pages)).toBe(3);
  });

  it("excludes entries marked read after loading in unreadOnly lists", () => {
    const first = makePage(["1", "2"]);
    // Entries 1/2 were marked read via deferred removal and still sit in the cache.
    first.entries[0]!.read = true;
    first.entries[1]!.read = true;
    const pages = [first, makePage(["3", "4"])];

    expect(
      countLoadedEntriesMatchingFilter(pages, { unreadOnly: true }),
    ).toBe(2);
  });

  it("excludes entries unstarred after loading in starredOnly lists", () => {
    const pages = [
      makePage(["1", "2"], { starred: true }),
      makePage(["3"], { starred: false }),
    ];

    expect(
      countLoadedEntriesMatchingFilter(pages, { starredOnly: true }),
    ).toBe(2);
  });

  it("applies both flags together (unread AND starred)", () => {
    const pages = [
      makePage(["1"], { read: false, starred: true }),
      makePage(["2"], { read: true, starred: true }),
      makePage(["3"], { read: false, starred: false }),
    ];

    expect(
      countLoadedEntriesMatchingFilter(pages, {
        unreadOnly: true,
        starredOnly: true,
      }),
    ).toBe(1);
  });
});
