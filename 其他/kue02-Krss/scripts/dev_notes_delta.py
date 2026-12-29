#!/usr/bin/env python3
"""开发版增量更新说明：只输出当前更新说明里相对上一个开发版新增的条目。

用法：dev_notes_delta.py <上一个开发版的说明文件> <当前说明文件>
- 上一个说明为空或没有任何条目（例如某个版本线的首个开发版）时，原样输出当前说明全文；
- 否则按当前说明的分节结构，只输出上次没有的新增条目（被改写的条目按新增处理）。

两份说明都是 Keep a Changelog 形态：`### Added` 等三级标题 + `- ` 开头的条目；
三级标题下可带 `#### 插件名` 等四级分组标题，输出时保留分组结构。
"""

import re
import sys
from pathlib import Path

BULLET_RE = re.compile(r"^\s*-\s+")
SECTION_PREFIX = "### "
SUBSECTION_PREFIX = "#### "


def parse_sections(text: str) -> list[tuple[str, list[tuple[str, list[str]]]]]:
    """把说明解析为 [(三级标题, [(四级标题, [条目行...]), ...]), ...]，标题保留原样。"""
    sections: list[tuple[str, list[tuple[str, list[str]]]]] = []
    heading = ""
    groups: list[tuple[str, list[str]]] = []
    subheading = ""
    bullets: list[str] = []

    def flush_group() -> None:
        nonlocal subheading, bullets
        if subheading or bullets:
            groups.append((subheading, bullets))
        subheading = ""
        bullets = []

    def flush_section() -> None:
        nonlocal heading, groups
        flush_group()
        if heading or groups:
            sections.append((heading, groups))
        heading = ""
        groups = []

    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith(SUBSECTION_PREFIX):
            flush_group()
            subheading = line
        elif line.startswith(SECTION_PREFIX):
            flush_section()
            heading = line
        elif BULLET_RE.match(line):
            bullets.append(line)
    flush_section()
    return sections


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: dev_notes_delta.py <prev.md> <current.md>", file=sys.stderr)
        return 2
    prev_path, cur_path = Path(sys.argv[1]), Path(sys.argv[2])
    prev_text = prev_path.read_text(encoding="utf-8") if prev_path.is_file() else ""
    cur_text = cur_path.read_text(encoding="utf-8") if cur_path.is_file() else ""
    prev_bullets = {
        b
        for _, groups in parse_sections(prev_text)
        for _, bullets in groups
        for b in bullets
    }

    # 上一个开发版没有条目（首个开发版 / 旧说明不存在）：展示当前完整说明。
    if not prev_bullets:
        sys.stdout.write(cur_text.rstrip() + ("\n" if cur_text.strip() else ""))
        return 0

    added_sections: list[tuple[str, list[tuple[str, list[str]]]]] = []
    for heading, groups in parse_sections(cur_text):
        added_groups: list[tuple[str, list[str]]] = []
        for subheading, bullets in groups:
            added = [b for b in bullets if b not in prev_bullets]
            if added:
                added_groups.append((subheading, added))
        if added_groups:
            added_sections.append((heading, added_groups))

    if not added_sections:
        return 0

    out: list[str] = []
    for heading, added_groups in added_sections:
        if heading:
            out.append(heading)
            out.append("")
        for subheading, added in added_groups:
            if subheading:
                out.append(subheading)
                out.append("")
            out.extend(added)
            out.append("")
    sys.stdout.write("\n".join(out).rstrip() + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())