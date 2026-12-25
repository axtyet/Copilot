/**
 * 视频时长格式化：秒 → mm:ss / h:mm:ss。
 * 无有效时长（缺省 / 非法 / 负数）返回 null，卡片据此决定是否显示角标。
 */
export function formatDuration(totalSeconds?: number | null): string | null {
  if (
    totalSeconds == null ||
    !Number.isFinite(totalSeconds) ||
    totalSeconds < 0
  ) {
    return null;
  }

  const total = Math.round(totalSeconds);
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const seconds = total % 60;
  const pad = (value: number) => value.toString().padStart(2, "0");

  return hours > 0
    ? `${hours}:${pad(minutes)}:${pad(seconds)}`
    : `${minutes}:${pad(seconds)}`;
}
