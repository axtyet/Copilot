import { describe, expect, it, beforeEach } from "vitest";
import { findInlineRole, roleElements } from "@/lib/inline-role";

/**
 * 纯逻辑：DOM 节点 → 角色 的归类（不渲染 React）。
 * 保证「点哪都落到 13 个角色之一」，且标题里的链接归 title、表格取整张 table。
 */
function makeRoot(html: string): HTMLElement {
  const root = document.createElement("article");
  root.className = "entry-content";
  root.innerHTML = html;
  document.body.appendChild(root);
  return root;
}

describe("findInlineRole", () => {
  beforeEach(() => {
    document.body.innerHTML = "";
  });

  it("标题里的链接也算 title", () => {
    const root = makeRoot(`<header><h1 class="entry-title"><a href="#">标题</a></h1></header>`);
    const a = root.querySelector("a")!;
    expect(findInlineRole(a, root)).toEqual({ role: "title", el: root.querySelector(".entry-title") });
  });

  it("元信息行 → meta", () => {
    const root = makeRoot(`<div class="entry-meta"><span>来源</span></div>`);
    const span = root.querySelector("span")!;
    expect(findInlineRole(span, root)).toEqual({ role: "meta", el: root.querySelector(".entry-meta") });
  });

  it("小标题按级别分档（h2/h3/h4/h5-h6），段落里的加粗 → strong", () => {
    const root = makeRoot(
      `<div class="reading-prose"><h2>二级</h2><h3>三级</h3><h4>四级</h4><h5>五级</h5><h6>六级</h6><p>正文<strong>重点</strong></p></div>`,
    );
    expect(findInlineRole(root.querySelector("h2")!, root)?.role).toBe("h2");
    expect(findInlineRole(root.querySelector("h3")!, root)?.role).toBe("h3");
    expect(findInlineRole(root.querySelector("h4")!, root)?.role).toBe("h4");
    expect(findInlineRole(root.querySelector("h5")!, root)?.role).toBe("headingSmall");
    expect(findInlineRole(root.querySelector("h6")!, root)?.role).toBe("headingSmall");
    const strong = root.querySelector("strong")!;
    expect(findInlineRole(strong, root)?.role).toBe("strong");
    const p = root.querySelector("p")!;
    expect(findInlineRole(p, root)?.role).toBe("body");
  });

  it("链接 → link，图片 → image，引用 → quote", () => {
    const root = makeRoot(
      `<div class="reading-prose"><p><a href="#">链接文字</a></p><img src="x.png" alt=""><blockquote>引用</blockquote></div>`,
    );
    expect(findInlineRole(root.querySelector("a")!, root)?.role).toBe("link");
    expect(findInlineRole(root.querySelector("img")!, root)?.role).toBe("image");
    expect(findInlineRole(root.querySelector("blockquote")!, root)?.role).toBe("quote");
  });

  it("点引用块里的正文段落 → quote（不是 body）", () => {
    const root = makeRoot(`<div class="reading-prose"><blockquote><p>引用正文</p></blockquote></div>`);
    const p = root.querySelector("blockquote p")!;
    expect(findInlineRole(p, root)).toEqual({ role: "quote", el: root.querySelector("blockquote") });
  });

  it("段落里的行内 <code> → body（只有代码块的 code 才是 code 角色）", () => {
    const root = makeRoot(`<div class="reading-prose"><p>行内 <code>x</code> 代码</p></div>`);
    const code = root.querySelector("p code")!;
    expect(findInlineRole(code, root)?.role).toBe("body");
  });

  it("代码块 → code（取整个 pre），表格 → table（取整个 table）", () => {
    const root = makeRoot(
      `<div class="reading-prose"><pre><code>const a = 1</code></pre><table><tbody><tr><td>格</td></tr></tbody></table></div>`,
    );
    const code = root.querySelector("code")!;
    expect(findInlineRole(code, root)).toEqual({ role: "code", el: root.querySelector("pre") });
    const td = root.querySelector("td")!;
    expect(findInlineRole(td, root)).toEqual({ role: "table", el: root.querySelector("table") });
  });

  it("根元素/无可归类节点 → null", () => {
    const root = makeRoot(`<div class="reading-prose"><div><span>裸 span</span></div></div>`);
    expect(findInlineRole(root, root)).toBeNull();
    expect(findInlineRole(root.querySelector("span")!, root)).toBeNull();
  });
});

/**
 * roleElements：悬浮某角色时返回「文中所有同类元素」，用于同类联动高亮。
 * 覆盖 10 个角色，并重点验证重叠边界：body 不含 quote/table 内的段落，code 只返回 pre。
 */
describe("roleElements", () => {
  beforeEach(() => {
    document.body.innerHTML = "";
  });

  function makeFixture(): HTMLElement {
    // 结构：header（title + meta）+ prose（h2×2 / h3 / p×2 / a / strong / blockquote>p / pre>code / table / figure>img / 裸 img）
    return makeRoot(`
      <header>
        <h1 class="entry-title">文章标题</h1>
        <div class="entry-meta">元信息</div>
      </header>
      <div class="reading-prose">
        <h2>小标题一</h2>
        <h2>小标题二</h2>
        <h3>三级标题</h3>
        <p>第一段 <a href="#">正文链接</a> <strong>加粗</strong></p>
        <p>第二段 <code>行内代码</code></p>
        <blockquote><p>引用里的段落</p></blockquote>
        <pre><code>const a = 1</code></pre>
        <table><tbody><tr><td>格</td></tr></tbody></table>
        <figure><img src="fig.png" alt=""></figure>
        <img src="bare.png" alt="">
      </div>
    `);
  }

  it("title / meta 各自只命中容器", () => {
    const root = makeFixture();
    expect(roleElements(root, "title")).toEqual([root.querySelector(".entry-title")]);
    expect(roleElements(root, "meta")).toEqual([root.querySelector(".entry-meta")]);
  });

  it("h2 档只返回 h2（不含 h1 标题、不含 h3）", () => {
    const root = makeFixture();
    const els = roleElements(root, "h2");
    expect(els).toHaveLength(2);
    expect(els.every((el) => el.tagName === "H2")).toBe(true);
  });

  it("body 只返回正文段落，不含 quote 里的段落", () => {
    const root = makeFixture();
    const els = roleElements(root, "body");
    const quoteP = root.querySelector("blockquote p")!;
    expect(els).toHaveLength(2);
    expect(els).not.toContain(quoteP);
    // 两个正文段落都在结果里
    const paragraphs = Array.from(root.querySelectorAll(".reading-prose > p"));
    expect(els).toEqual(paragraphs);
  });

  it("image 返回文中所有图片（含 figure 内与裸 img）", () => {
    const root = makeFixture();
    const els = roleElements(root, "image");
    expect(els).toHaveLength(2);
    expect(els.every((el) => el.tagName === "IMG")).toBe(true);
  });

  it("link 返回正文链接且排除代码里的 a", () => {
    const root = makeFixture();
    // 加一个代码块内的 a，验证被排除
    root.querySelector("pre code")!.innerHTML = `<a href="#">code link</a>`;
    const els = roleElements(root, "link");
    expect(els).toHaveLength(1);
    expect(els[0]).toBe(root.querySelector("p a"));
  });

  it("quote 返回全部 blockquote", () => {
    const root = makeFixture();
    expect(roleElements(root, "quote")).toEqual([root.querySelector("blockquote")]);
  });

  it("code 只返回 pre，不重复命中 pre 里的 code", () => {
    const root = makeFixture();
    const els = roleElements(root, "code");
    expect(els).toHaveLength(1);
    expect(els[0]?.tagName).toBe("PRE");
  });

  it("table 返回整张 table", () => {
    const root = makeFixture();
    expect(roleElements(root, "table")).toEqual([root.querySelector("table")]);
  });

  it("strong 返回 strong 与 b", () => {
    const root = makeFixture();
    root.querySelector(".reading-prose > p")!.insertAdjacentHTML("beforeend", "<b>粗</b>");
    const els = roleElements(root, "strong");
    expect(els).toHaveLength(2);
    expect(els.map((el) => el.tagName).sort()).toEqual(["B", "STRONG"]);
  });

  it("只保留 root 后代：传入子节点为 root 时不越界", () => {
    const root = makeFixture();
    const prose = root.querySelector(".reading-prose") as HTMLElement;
    // 以 prose 为 root 时，header 里的 title 不在其中
    expect(roleElements(prose, "title")).toHaveLength(0);
    expect(roleElements(prose, "h2")).toHaveLength(2);
    expect(roleElements(prose, "h3")).toHaveLength(1);
  });
});
