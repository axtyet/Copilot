import type { ReadingRole } from "@/lib/reading-style";

/**
 * 正文就地编辑：把「DOM 节点」翻译成「角色」。
 *
 * 规则不是「每个节点都能点」，而是按语义就近归类（点段落里的加粗 → strong，
 * 点二级标题 → h2、三级 → h3、四级 → h4、五/六级 → headingSmall），
 * 最后落到 13 个角色之一，与设置页的按角色精修一一对应。
 * 返回要描边/编辑的那个元素（表格取整个 table，代码取 pre，避免一格一格跳）。
 */

const TABLE_TAGS = new Set(["TABLE", "THEAD", "TBODY", "TFOOT", "TR", "TH", "TD"]);
/** 标题标签 → 角色：小标题按级别分档，改三级不会动到二级。 */
const HEADING_ROLES: Record<string, ReadingRole> = {
  H2: "h2",
  H3: "h3",
  H4: "h4",
  H5: "headingSmall",
  H6: "headingSmall",
};

function roleOfNode(el: Element): { role: ReadingRole; target: Element } | null {
  const tag = el.tagName;
  const headingRole = HEADING_ROLES[tag];
  if (headingRole) return { role: headingRole, target: el };
  if (tag === "BLOCKQUOTE") return { role: "quote", target: el };
  if (tag === "PRE") return { role: "code", target: el };
  if (tag === "CODE") {
    // 只有代码块里的 <code> 才算「代码」角色；段落里的行内 <code> 仍归正文，
    // 否则点行内代码会误命中只作用于 pre 的代码样式。
    const pre = el.closest("pre");
    return pre ? { role: "code", target: pre } : null;
  }
  if (tag === "STRONG" || tag === "B") return { role: "strong", target: el };
  if (tag === "A") return { role: "link", target: el };
  if (tag === "IMG") return { role: "image", target: el };
  if (TABLE_TAGS.has(tag)) {
    const table = el.closest("table");
    return { role: "table", target: table ?? el };
  }
  if (tag === "P" || tag === "LI" || tag === "UL" || tag === "OL") {
    return { role: "body", target: el.tagName === "LI" || tag === "UL" || tag === "OL" ? el.closest("li, ul, ol") ?? el : el };
  }
  return null;
}

/**
 * 从点击目标向上找最近的可编辑角色。
 * 标题/元信息是 `header` 里的独立容器（不是 prose 角色），优先单独判定，
 * 这样点标题里的超链接也归到 title，而不是被当成本文链接。
 */
export function findInlineRole(
  target: Element | null,
  root: Element,
): { role: ReadingRole; el: Element } | null {
  if (!target) return null;

  const title = target.closest(".entry-title");
  if (title && root.contains(title)) return { role: "title", el: title };

  const meta = target.closest(".entry-meta");
  if (meta && root.contains(meta)) return { role: "meta", el: meta };

  // 引用块：正文在 DOM 里是 <blockquote><p>…</p></blockquote>，点正文段落时
  // 先命中 P（会判成 body），所以要在上溯前先看是否落在 blockquote 内。
  const quote = target.closest("blockquote");
  if (quote && root.contains(quote)) return { role: "quote", el: quote };

  let current: Element | null = target;
  while (current && current !== root) {
    const hit = roleOfNode(current);
    if (hit) return { role: hit.role, el: hit.target };
    current = current.parentElement;
  }
  return null;
}

/**
 * 每个角色在 DOM 里对应的选择器（用于「同类联动高亮」：悬浮一个，描边全部同类）。
 * body 只取正文容器里的段落/列表项；quote/table/pre 内的同标签会在 roleElements 里
 * 按角色排除，避免一个节点同时被两个角色描边。
 */
export const ROLE_SELECTOR: Record<ReadingRole, string> = {
  title: ".entry-title",
  meta: ".entry-meta",
  h2: "h2",
  h3: "h3",
  h4: "h4",
  headingSmall: "h5, h6",
  quote: "blockquote",
  code: "pre",
  table: "table",
  image: ".reading-prose img",
  link: ".reading-prose a",
  strong: "strong, b",
  body: ".reading-prose p, .reading-prose li",
};

/**
 * 返回 root 内某角色的全部可高亮元素（去重、只保留 root 后代）。
 *
 * 边界处理（与 findInlineRole 的角色归属保持一致，避免重叠）：
 *  - body：排除嵌套在 blockquote / table / pre 里的 p、li（那些归 quote/table/code）；
 *  - link：排除 code / pre 里的 a（代码里的链接不算正文链接）；
 *  - code：选择器只取 pre，天然不会重复命中 pre 内的 code。
 */
export function roleElements(root: Element, role: ReadingRole): Element[] {
  const selected = Array.from(root.querySelectorAll(ROLE_SELECTOR[role]));
  const seen = new Set<Element>();
  const result: Element[] = [];
  for (const el of selected) {
    if (!root.contains(el)) continue;
    if (role === "body" && el.closest("blockquote, table, pre")) continue;
    if (role === "link" && el.closest("code, pre")) continue;
    if (seen.has(el)) continue;
    seen.add(el);
    result.push(el);
  }
  return result;
}
