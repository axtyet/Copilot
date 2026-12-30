import { describe, it, expect } from "vitest";
import { buildFeedFolderOptions, buildFeedFolderTree } from "./feed-folder-options";
import type { Folder } from "@/types/api";

function folder(overrides: Partial<Folder> & { id: string; name: string }): Folder {
  return {
    type: "article",
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...overrides,
  };
}

describe("buildFeedFolderOptions", () => {
  it("按完整父子层级展开（根 → 子 → 孙）并带 depth；首项固定无文件夹", () => {
    const folders = [
      folder({ id: "root", name: "技术" }),
      folder({ id: "child", name: "前端", parentId: "root" }),
      folder({ id: "grand", name: "框架", parentId: "child" }),
    ];
    expect(buildFeedFolderOptions(folders, "article", "无文件夹")).toEqual([
      { value: "", label: "无文件夹" },
      { value: "root", label: "技术", depth: 0 },
      { value: "child", label: "前端", depth: 1 },
      { value: "grand", label: "框架", depth: 2 },
    ]);
  });

  it("跨 type 父级、孤儿、自引用都当根；排除其它 type 与重复 id", () => {
    const folders = [
      folder({ id: "cross", name: "跨类型父级", parentId: "video-parent", sortOrder: 3 }),
      folder({ id: "orphan", name: "孤儿", parentId: "missing", sortOrder: 2 }),
      folder({ id: "self", name: "自引用", parentId: "self", sortOrder: 1 }),
      folder({ id: "other", name: "视频", type: "video" }),
      folder({ id: "video-parent", name: "视频父级", type: "video" }),
      folder({ id: "dup", name: "第一次" }),
      folder({ id: "dup", name: "重复" }),
      folder({ id: "child", name: "子", parentId: "cross" }),
    ];
    const options = buildFeedFolderOptions(folders, "article", "无文件夹");
    expect(options.map((o) => o.value)).toEqual([
      "",
      "dup",
      "self",
      "orphan",
      "cross",
      "child",
    ]);
    expect(options.find((o) => o.value === "dup")?.label).toBe("第一次");
    expect(options.find((o) => o.value === "child")?.depth).toBe(1);
    expect(options.every((o) => o.label !== "视频")).toBe(true);
    expect(options.every((o) => o.label !== "视频父级")).toBe(true);
  });

  it("兄弟按 sortOrder 升序，再按 name localeCompare，最后按 id 稳定排序", () => {
    const folders = [
      folder({ id: "b", name: "B 组", sortOrder: 1 }),
      folder({ id: "a", name: "A 组", sortOrder: 1 }),
      folder({ id: "first", name: "置顶", sortOrder: -1 }),
      folder({ id: "z", name: "置顶", sortOrder: -1 }),
      folder({ id: "last", name: "最后", sortOrder: 2 }),
      folder({ id: "child-z", name: "子 B", parentId: "a", sortOrder: 2 }),
      folder({ id: "child-a", name: "子 A", parentId: "a", sortOrder: 1 }),
    ];
    const options = buildFeedFolderOptions(folders, "article", "无文件夹");
    expect(options.map((o) => o.value)).toEqual([
      "",
      "first",
      "z",
      "a",
      "child-a",
      "child-z",
      "b",
      "last",
    ]);
    expect(options.find((o) => o.value === "child-a")?.depth).toBe(1);
  });

  it("成环时环上节点当根、防无限递归，环上节点的正常子节点仍挂在父级下", () => {
    const folders = [
      folder({ id: "a", name: "A", parentId: "b" }),
      folder({ id: "b", name: "B", parentId: "a" }),
      folder({ id: "c", name: "C", parentId: "a" }),
    ];
    const options = buildFeedFolderOptions(folders, "article", "无文件夹");
    expect(options.map((o) => o.value).sort()).toEqual(["", "a", "b", "c"].sort());
    // a / b 互为环上的父子，都当根；c 指向环上的 a，挂在 a 下（且不重复）
    expect(options.filter((o) => o.value === "a")).toHaveLength(1);
    expect(options.filter((o) => o.value === "b")).toHaveLength(1);
    expect(options.find((o) => o.value === "a")?.depth).toBe(0);
    expect(options.find((o) => o.value === "b")?.depth).toBe(0);
    expect(options.find((o) => o.value === "c")?.depth).toBe(1);
    expect(new Set(options.map((o) => o.value)).size).toBe(options.length);
  });

  it("同名不同层级用 value 区分且都能选中，depth 不同", () => {
    const folders = [
      folder({ id: "parent", name: "专题" }),
      folder({ id: "child", name: "专题", parentId: "parent" }),
    ];
    const options = buildFeedFolderOptions(folders, "article", "无文件夹");
    const matches = options.filter((o) => o.label === "专题");
    expect(matches.map((o) => o.value)).toEqual(["parent", "child"]);
    expect(matches.map((o) => o.depth)).toEqual([0, 1]);
  });

  it("feedType 缺失时只给无文件夹", () => {
    const folders = [folder({ id: "root", name: "技术" })];
    expect(buildFeedFolderOptions(folders, undefined, "无文件夹")).toEqual([
      { value: "", label: "无文件夹" },
    ]);
  });

  it("folder.type 缺失边界：运行期脏数据不视为同 type，不进入选项", () => {
    const dirty = [
      folder({ id: "ok", name: "正常" }),
      { ...folder({ id: "missing", name: "缺类型" }), type: undefined } as unknown as Folder,
    ];
    expect(buildFeedFolderOptions(dirty, "article", "无文件夹")).toEqual([
      { value: "", label: "无文件夹" },
      { value: "ok", label: "正常", depth: 0 },
    ]);
  });
});

describe("buildFeedFolderTree", () => {
  it("把 preorder + depth 选项还原成嵌套树，无文件夹项不进入树", () => {
    const options = buildFeedFolderOptions(
      [
        folder({ id: "root", name: "技术" }),
        folder({ id: "child", name: "前端", parentId: "root" }),
        folder({ id: "grand", name: "框架", parentId: "child" }),
        folder({ id: "other", name: "生活" }),
      ],
      "article",
      "无文件夹",
    );
    expect(buildFeedFolderTree(options)).toEqual([
      {
        value: "root",
        label: "技术",
        children: [
          {
            value: "child",
            label: "前端",
            children: [
              { value: "grand", label: "框架", children: [] },
            ],
          },
        ],
      },
      { value: "other", label: "生活", children: [] },
    ]);
  });

  it("只有无文件夹时返回空树", () => {
    expect(buildFeedFolderTree([{ value: "", label: "无文件夹" }])).toEqual([]);
  });
});
