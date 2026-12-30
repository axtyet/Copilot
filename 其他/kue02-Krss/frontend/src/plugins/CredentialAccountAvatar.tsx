import { Avatar } from "@heroui/react";
import { cn } from "@/lib/utils";
import { credentialAccountInitials } from "./credential-display";

/** 凭证账号头像：有头像用 HeroUI Avatar.Image，加载失败/无头像落文字占位。 */
export function CredentialAccountAvatar({
  account,
  displayName,
  className,
}: {
  account: { avatar?: string | null };
  displayName: string;
  className?: string;
}) {
  return (
    <Avatar size="sm" className={cn("shrink-0", className)}>
      {account.avatar ? (
        <Avatar.Image alt="" src={account.avatar} className="object-cover" />
      ) : null}
      <Avatar.Fallback
        aria-hidden="true"
        className="bg-primary/10 text-[10px] font-semibold text-primary"
      >
        {credentialAccountInitials(displayName)}
      </Avatar.Fallback>
    </Avatar>
  );
}
