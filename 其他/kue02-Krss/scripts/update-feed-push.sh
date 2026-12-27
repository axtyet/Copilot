#!/usr/bin/env bash
# 把 feed JSON 推送到专用分支 update-feed（stable.json / dev.json），并 purge jsDelivr 缓存。
#
# 用法：update-feed-push.sh <channel> <jsonPath> <repo>
# 环境：GITHUB_TOKEN（contents:write）、GITHUB_SERVER_URL（默认 github.com）
#
# 设计要点：
# - 只推 update-feed 分支，不碰 main；commit message 带 [skip ci]，不触发其他 workflow。
# - 并发推送冲突：push 被拒（non-fast-forward）后重新 fetch、对齐远端树、重放本地 JSON 再推，最多 3 次。
# - 认证走 http.extraHeader（Basic x-access-token，兼容 Actions GITHUB_TOKEN），token 不落 remote URL / 不进 git 历史。
set -euo pipefail

channel="${1:?channel required}"
json_path="${2:?json path required}"
repo="${3:?repo required}"
github_server="${GITHUB_SERVER_URL:-https://github.com}"
token="${GITHUB_TOKEN:-}"

if [[ -z "$token" ]]; then
  echo "GITHUB_TOKEN is required" >&2
  exit 1
fi

# cd 到临时目录之前先把 JSON 路径转成绝对路径并校验存在；否则 cp 入参相对路径在新目录里找不到。
if [[ ! -f "$json_path" ]]; then
  echo "feed json not found: $json_path" >&2
  exit 1
fi
json_path="$(cd "$(dirname "$json_path")" && pwd)/$(basename "$json_path")"

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
cd "$work_dir"

git init -q
git config user.name "krss-bot"
git config user.email "bot@krss.local"
git config http.extraHeader "Authorization: basic $(printf 'x-access-token:%s' "$token" | base64 | tr -d '\n')"
git remote add origin "$github_server/$repo.git"

branch="update-feed"
json_name="${channel}.json"

# 对齐远端已有分支（首次发布时远端还没有，属正常）。
git fetch --quiet origin "$branch" 2>/dev/null || true
if git show-ref --quiet "refs/remotes/origin/$branch"; then
  git checkout -q -B "$branch" "origin/$branch"
else
  git checkout -q --orphan "$branch"
fi

write_feed() {
  cp "$json_path" "$work_dir/$json_name"
  git add "$json_name"
}

commit_feed() {
  git -c user.name="krss-bot" -c user.email="bot@krss.local" commit -q \
    -m "chore: update ${channel} feed [skip ci]"
}

write_feed

# 首次提交时孤儿分支没有历史，commit 照常工作；重放冲突时先对齐远端再重放。
retry=3
for attempt in 1 2 3; do
  if git diff --cached --quiet; then
    echo "feed branch already up to date"
    break
  fi
  commit_feed
  if git push -q origin "HEAD:$branch"; then
    break
  fi
  if [[ "$attempt" -eq "$retry" ]]; then
    echo "push to $branch failed after $retry attempts" >&2
    exit 1
  fi
  echo "push rejected, re-syncing with remote (attempt $attempt/$retry)" >&2
  git fetch --quiet origin "$branch"
  git reset --quiet --hard "origin/$branch"
  write_feed
done

# purge jsDelivr 缓存，缩短新 feed 的生效延迟；失败不阻断发布（缓存 TTL 内自然过期）。
cdn="https://purge.jsdelivr.net/gh/$repo@$branch/$json_name"
echo "purging jsDelivr: $cdn"
curl -fsS "$cdn" || echo "warn: jsDelivr purge failed" >&2

echo "feed pushed: $repo@$branch/$json_name"
