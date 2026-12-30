/**
 * 评论区专用线性图标：24 网格、描边 currentColor、fill=none，与 `ui/icons.tsx` 既有
 * ChevronIcon 同风格（strokeWidth 2、圆头圆角）。仅评论区使用，不污染全局图标文件。
 */

interface CommentIconProps {
  className?: string;
}

export function ThumbsUpIcon({ className }: CommentIconProps) {
  return (
    <svg
      className={className}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth={2}
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden="true"
    >
      <path d="M7 10v11H4a1 1 0 0 1-1-1v-9a1 1 0 0 1 1-1h3Z" />
      <path d="M7 10l4.5-6.2a2 2 0 0 1 3.5 1.7L14 10h4.5a2 2 0 0 1 2 2.4l-1.5 7A2 2 0 0 1 17 21H7" />
    </svg>
  );
}

export function ReplyIcon({ className }: CommentIconProps) {
  return (
    <svg
      className={className}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth={2}
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden="true"
    >
      <path d="M9 17 4 12l5-5" />
      <path d="M4 12h10a5 5 0 0 1 5 5v3" />
    </svg>
  );
}

/** 两段式按钮 stage1：回评论区顶部（两条横杠 + 上箭头）。 */
export function ToCommentsIcon({ className }: CommentIconProps) {
  return (
    <svg
      className={className}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth={2}
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden="true"
    >
      <path d="M12 19V9" />
      <path d="m8 13 4-4 4 4" />
      <path d="M7 21h10" />
    </svg>
  );
}
