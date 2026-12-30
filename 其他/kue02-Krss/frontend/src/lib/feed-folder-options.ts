import type { ContentType, Folder } from "@/types/api";
import type { SelectOption } from "@/components/ui/select";

/**
 * 构建编辑订阅弹窗的文件夹下拉选项：列出与订阅同内容类型的全部文件夹，保留任意深度父子层级。
 *
 * - 只保留 `folder.type === feedType` 的文件夹，重复 id 只取第一条；
 * - parentId 指向同类型集合外 / 缺失 / 自身时当根；
 * - 兄弟按 `sortOrder` 升序，再按 `name.localeCompare`，最后按 id 兜底（稳定）；
 * - 成环节点整体当根（避免互相引用消失），环上的正常子节点仍挂在父节点下；
 * - 首项固定是「无文件夹」（value 空串），其余选项带 `depth` 供 Select 缩进渲染。
 */
export function buildFeedFolderOptions(
  folders: Folder[],
  feedType: ContentType | undefined,
  noFolderLabel: string,
): SelectOption[] {
  const byId = new Map<string, Folder>();
  if (feedType !== undefined) {
    for (const folder of folders) {
      if (folder.type !== feedType || byId.has(folder.id)) continue;
      byId.set(folder.id, folder);
    }
  }

  const parentOf = new Map<string, string>();
  for (const folder of byId.values()) {
    const parentId = folder.parentId;
    if (parentId && parentId !== folder.id && byId.has(parentId)) {
      parentOf.set(folder.id, parentId);
    }
  }

  // 找出处在环上的节点：沿 parent 链走，第一次重复出现的位置到路径末尾就是环。
  const cyclic = new Set<string>();
  for (const start of byId.keys()) {
    const path: string[] = [];
    const index = new Map<string, number>();
    let current: string | undefined = start;
    while (current && !index.has(current)) {
      index.set(current, path.length);
      path.push(current);
      current = parentOf.get(current);
    }
    if (current && index.has(current)) {
      for (let i = index.get(current)!; i < path.length; i += 1) {
        const node = path[i];
        if (node) cyclic.add(node);
      }
    }
  }

  const effectiveParentOf = (id: string): string | null => {
    const parentId = parentOf.get(id);
    if (!parentId) return null;
    // 两个环上节点互为父子时都当根；环上节点指向非环节点时仍保留在父节点下。
    if (cyclic.has(id) && cyclic.has(parentId)) return null;
    return parentId;
  };

  const childrenOf = new Map<string | null, Folder[]>();
  for (const folder of byId.values()) {
    const parentId = effectiveParentOf(folder.id);
    const list = childrenOf.get(parentId);
    if (list) list.push(folder);
    else childrenOf.set(parentId, [folder]);
  }

  const compareSiblings = (a: Folder, b: Folder) =>
    (a.sortOrder ?? 0) - (b.sortOrder ?? 0) ||
    a.name.localeCompare(b.name) ||
    a.id.localeCompare(b.id);

  const sortedChildren = (parentId: string | null) =>
    [...(childrenOf.get(parentId) ?? [])].sort(compareSiblings);

  const options: SelectOption[] = [{ value: "", label: noFolderLabel }];
  const visited = new Set<string>();
  const walk = (folder: Folder, depth: number) => {
    if (visited.has(folder.id)) return;
    visited.add(folder.id);
    options.push({ value: folder.id, label: folder.name, depth });
    for (const child of sortedChildren(folder.id)) walk(child, depth + 1);
  };

  for (const root of sortedChildren(null)) walk(root, 0);
  // 兜底：理论上上面已覆盖所有节点；若出现意外遗漏按根补上，保证不丢选项、不重复。
  for (const folder of [...byId.values()].sort(compareSiblings)) {
    if (!visited.has(folder.id)) walk(folder, 0);
  }
  return options;
}
/** 文件夹树节点：由 `buildFeedFolderOptions` 的 preorder + depth 还原成带 children 的层级树。 */
export interface FeedFolderTreeNode {
  value: string;
  label: string;
  children: FeedFolderTreeNode[];
}

/**
 * 把扁平选项还原成树：首项空 value（无文件夹）与树分开，其余按 depth 嵌套。
 * 只用于需要可折叠树形展示的选择器（编辑订阅的文件夹选择）；层级语义与扁平选项完全一致。
 */
export function buildFeedFolderTree(options: SelectOption[]): FeedFolderTreeNode[] {
  const roots: FeedFolderTreeNode[] = [];
  const stack: FeedFolderTreeNode[] = [];
  for (const option of options) {
    if (option.value === "") continue;
    const depth = option.depth ?? 0;
    const node: FeedFolderTreeNode = {
      value: option.value,
      label: option.label,
      children: [],
    };
    while (stack.length > depth) stack.pop();
    const parent = stack[stack.length - 1];
    if (depth > 0 && parent) {
      parent.children.push(node);
    } else {
      roots.push(node);
    }
    stack.push(node);
  }
  return roots;
}
