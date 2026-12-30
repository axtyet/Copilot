interface CommentSkeletonProps {
  rows?: number;
}

/** 首屏 / 回复加载骨架：灰条 + 圆角，无渐变、不闪烁。 */
export function CommentSkeleton({ rows = 4 }: CommentSkeletonProps) {
  return (
    <div aria-hidden="true" className="space-y-4 py-2">
      {Array.from({ length: rows }).map((_, index) => (
        <div key={index} className="flex gap-3">
          <div className="size-10 shrink-0 rounded-full bg-secondary/60" />
          <div className="flex-1 space-y-2 pt-1">
            <div className="h-3 w-1/3 rounded-md bg-secondary/60" />
            <div className="h-3 w-2/3 rounded-md bg-secondary/60" />
          </div>
        </div>
      ))}
    </div>
  );
}
