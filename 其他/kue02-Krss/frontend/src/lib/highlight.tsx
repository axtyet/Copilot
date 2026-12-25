/* eslint-disable react-refresh/only-export-components -- 纯函数 splitHighlight 与渲染组件同文件导出，便于复用与单测 */
import type { ReactNode } from "react";
import { cn } from "@/lib/utils";

export interface HighlightSegment {
  text: string;
  /** true = 命中关键词的片段 */
  match: boolean;
}

/**
 * 把文本按关键词（大小写不敏感）拆成「命中 / 未命中」片段。
 * 纯函数，便于单测；React 渲染交给 HighlightText。
 * 用 indexOf 循环而不是正则，避免用户输入里的正则元字符需要转义。
 */
export function splitHighlight(text: string, query: string): HighlightSegment[] {
  if (!text) return [];
  const needle = query.trim();
  if (!needle) return [{ text, match: false }];

  const lowerText = text.toLowerCase();
  const lowerNeedle = needle.toLowerCase();
  const segments: HighlightSegment[] = [];

  let from = 0;
  let hit = lowerText.indexOf(lowerNeedle, from);
  while (hit !== -1) {
    if (hit > from) segments.push({ text: text.slice(from, hit), match: false });
    segments.push({ text: text.slice(hit, hit + needle.length), match: true });
    from = hit + needle.length;
    hit = lowerText.indexOf(lowerNeedle, from);
  }
  if (from < text.length) segments.push({ text: text.slice(from), match: false });

  return segments.length > 0 ? segments : [{ text, match: false }];
}

interface HighlightTextProps {
  text: string;
  query: string;
  /** 命中片段（<mark>）追加的类名；默认透明背景 + 加粗前景，融入既有排版 */
  markClassName?: string;
}

/**
 * 渲染带关键词高亮的文本：命中片段用 <mark> 包裹，
 * 不使用 dangerouslySetInnerHTML，避免 XSS 与富文本注入风险。
 */
export function HighlightText({
  text,
  query,
  markClassName = "bg-transparent text-foreground font-medium",
}: HighlightTextProps): ReactNode {
  const segments = splitHighlight(text, query);
  if (segments.length === 1 && !segments[0]?.match) return text;

  return (
    <>
      {segments.map((segment, index) =>
        segment.match ? (
          <mark key={index} className={cn(markClassName)}>
            {segment.text}
          </mark>
        ) : (
          <span key={index}>{segment.text}</span>
        ),
      )}
    </>
  );
}
