import { useTranslation } from "react-i18next";
import { isSafeUrl } from "@/lib/url";
import { cn } from "@/lib/utils";
import { FeedAvatar } from "@/components/ui/feed-avatar";
import { Tooltip, TooltipContent, TooltipTrigger } from "@/components/ui/tooltip";
import type { CommentAuthor as CommentAuthorType } from "./comments.types";

interface CommentAvatarProps {
  author: CommentAuthorType;
  /** 头像边长 px；顶层 40 / 楼中楼 28 */
  size?: number;
  className?: string;
}

interface CommentAuthorProps {
  author: CommentAuthorType;
  className?: string;
}

function safeProfileUrl(author: CommentAuthorType): string | undefined {
  return author.profileUrl && isSafeUrl(author.profileUrl) ? author.profileUrl : undefined;
}

/**
 * 评论头像（左列单独渲染，不携带名字/时间/动作）。
 * `profileUrl` 合法时头像本身是新标签外链；无主页标识时是静态头像。
 */
export function CommentAvatar({ author, size = 40, className }: CommentAvatarProps) {
  const { t } = useTranslation();
  const safeProfile = safeProfileUrl(author);
  const avatarUrl =
    author.avatarUrl && isSafeUrl(author.avatarUrl) ? author.avatarUrl : undefined;

  const avatar = (
    <FeedAvatar
      src={avatarUrl}
      size={size}
      rounded="circle"
      alt={author.name}
      referrerPolicy="no-referrer"
      className="object-cover"
    />
  );

  if (!safeProfile) {
    return (
      <span data-slot="comment-avatar" className={cn("inline-flex shrink-0", className)}>
        {avatar}
      </span>
    );
  }

  return (
    <a
      data-slot="comment-avatar-link"
      href={safeProfile}
      target="_blank"
      rel="noopener noreferrer"
      aria-label={t("comments.author_profile_tooltip")}
      className={cn(
        "inline-flex shrink-0 rounded-full transition-opacity hover:opacity-80",
        className,
      )}
    >
      {avatar}
    </a>
  );
}

/**
 * 评论作者名（右列作者行）。`profileUrl` 合法时名字是新标签外链并带主页 tooltip；
 * 无主页标识时是静态文本。顶层评论与楼中楼回复共用。
 */
export function CommentAuthor({ author, className }: CommentAuthorProps) {
  const { t } = useTranslation();
  const safeProfile = safeProfileUrl(author);
  const name = (
    <span className="min-w-0 truncate text-sm font-medium text-foreground">
      {author.name}
    </span>
  );

  if (!safeProfile) {
    return (
      <div
        data-slot="comment-author"
        className={cn("flex min-w-0 items-center", className)}
      >
        {name}
      </div>
    );
  }

  const link = (
    <a
      data-slot="comment-author-link"
      href={safeProfile}
      target="_blank"
      rel="noopener noreferrer"
      className="flex min-w-0 items-center rounded-sm transition-colors hover:underline underline-offset-2"
    >
      {name}
    </a>
  );

  return (
    <div data-slot="comment-author" className={cn("flex min-w-0 items-center", className)}>
      <Tooltip>
        <TooltipTrigger asChild>{link}</TooltipTrigger>
        <TooltipContent>{t("comments.author_profile_tooltip")}</TooltipContent>
      </Tooltip>
    </div>
  );
}