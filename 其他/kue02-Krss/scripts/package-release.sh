#!/usr/bin/env bash
# 打包 Krss 运行包（设计稿 docs/dev/design-更新通道-v1.md §5）：
# 双架构 krss-server（CGO_ENABLED=0，静态二进制）+ 前端 dist → tar.gz，附 checksums.txt 与 manifest.json。
# 本地和 CI 跑同一份：release.yml（稳定版，挂正式 Release）与 docker-build.yml（开发版，挂 develop prerelease）。
set -euo pipefail

VERSION=""
COMMIT=""
BUILD_TIME=""
CHANNEL="stable"
ARCHES="amd64 arm64"
OUT_DIR=""
NOTES_FILE=""
SKIP_FRONTEND=0

usage() {
    cat <<'EOF'
用法: scripts/package-release.sh --version <semver> [选项]
  --version <semver>     版本号（必填，如 1.5.0 或 1.4.7-dev.1234+abc1234）
  --commit <sha>         提交（默认 git 短 sha）
  --built-at <rfc3339>   构建时间（默认当前 UTC 时间）
  --channel <stable|dev> 发布通道（默认 stable）
  --arches "<a b>"       目标架构（默认 "amd64 arm64"）
  --out <dir>            输出目录（默认 dist-release）
  --notes-file <file>    写进 manifest.notes 的更新说明（纯文本）
  --skip-frontend        跳过前端构建（要求 frontend/dist 已存在）

环境变量：
  KRSS_PLUGIN_OFFICIAL_SIGNING_KEYS_JSON  官方插件签名公钥 JSON（非机密，缺省用内置官方公钥）
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --version)
            VERSION="${2:-}"
            shift 2
            ;;
        --commit)
            COMMIT="${2:-}"
            shift 2
            ;;
        --built-at)
            BUILD_TIME="${2:-}"
            shift 2
            ;;
        --channel)
            CHANNEL="${2:-}"
            shift 2
            ;;
        --arches)
            ARCHES="${2:-}"
            shift 2
            ;;
        --out)
            OUT_DIR="${2:-}"
            shift 2
            ;;
        --notes-file)
            NOTES_FILE="${2:-}"
            shift 2
            ;;
        --skip-frontend)
            SKIP_FRONTEND=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown argument: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [ -z "$VERSION" ]; then
    echo "error: --version is required" >&2
    usage >&2
    exit 1
fi
# 版本号会进文件名和 manifest，限制字符集（SemVer 允许的字符）。
case "$VERSION" in
    *[!0-9A-Za-z.+-]*)
        echo "error: invalid version: $VERSION" >&2
        exit 1
        ;;
esac
case "$CHANNEL" in
    stable|dev) ;;
    *)
        echo "error: invalid channel: $CHANNEL (want stable or dev)" >&2
        exit 1
        ;;
esac
if [ -z "$ARCHES" ]; then
    echo "error: --arches is empty" >&2
    exit 1
fi

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
export PATH="$HOME/go/bin:$PATH"

# 官方插件签名公钥（非机密）通过 ldflags 注入宿主：运行时 default 推导为 enforce。
DEFAULT_OFFICIAL_SIGNING_KEYS_JSON='{"official-2026-12":"0oc9YU4uD6uvpEIiGxzTQif1asuX3wdzrLMF9pCkvtc"}'
OFFICIAL_SIGNING_KEYS_JSON="${KRSS_PLUGIN_OFFICIAL_SIGNING_KEYS_JSON:-$DEFAULT_OFFICIAL_SIGNING_KEYS_JSON}"


COMMIT="${COMMIT:-$(git rev-parse --short=7 HEAD 2>/dev/null || echo unknown)}"
BUILD_TIME="${BUILD_TIME:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
if [ -z "$OUT_DIR" ]; then
    OUT_DIR="$ROOT/dist-release"
fi
mkdir -p "$OUT_DIR"
OUT_DIR=$(cd "$OUT_DIR" && pwd)

if [ "$SKIP_FRONTEND" != "1" ]; then
    (cd frontend && bun install --frozen-lockfile && bun run build)
fi
if [ ! -f frontend/dist/index.html ]; then
    echo "error: frontend/dist/index.html missing (run bun run build or drop --skip-frontend)" >&2
    exit 1
fi

LDFLAGS="-s -w \
 -X krss/backend/internal/config.AppVersion=${VERSION} \
 -X krss/backend/internal/config.AppCommit=${COMMIT} \
 -X krss/backend/internal/config.AppBuildTime=${BUILD_TIME} \
 -X krss/backend/internal/config.AppChannel=${CHANNEL} \
 -X 'krss/backend/internal/service.builtinOfficialSigningKeysJSON=${OFFICIAL_SIGNING_KEYS_JSON}'"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/krss-package.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

# 1) 先用本机架构构建一次并执行 --version，取得 schemaVersion 并核对版本戳注入正确。
#    目标架构是 linux 交叉编译产物，本机可能跑不了，所以 schemaVersion 以这份为准（全架构同一源码）。
(
    cd backend
    CGO_ENABLED=0 go build -ldflags "$LDFLAGS" -o "$WORK/host-krss-server" ./cmd/server
)
HOST_VERSION_JSON=$("$WORK/host-krss-server" --version)
rm -f "$WORK/host-krss-server"
SCHEMA_VERSION=$(python3 - "$HOST_VERSION_JSON" <<'PY'
import json
import sys
print(json.loads(sys.argv[1])["schemaVersion"])
PY
)
python3 - "$VERSION" "$COMMIT" "$HOST_VERSION_JSON" <<'PY'
import json
import sys
want_version, want_commit, raw = sys.argv[1], sys.argv[2], sys.argv[3]
info = json.loads(raw)
if info.get("version") != want_version or info.get("commit") != want_commit:
    raise SystemExit(f"error: --version mismatch: got {info}, want version={want_version} commit={want_commit}")
PY

# 2) 逐个架构交叉编译并打包（归档根目录就是 krss-server 与 dist/，更新器按这个结构解包）。
for arch in $ARCHES; do
    stage="$WORK/$arch"
    mkdir -p "$stage"
    (
        cd backend
        CGO_ENABLED=0 GOOS=linux GOARCH="$arch" go build -ldflags "$LDFLAGS" -o "$stage/krss-server" ./cmd/server
    )
    cp -R frontend/dist "$stage/dist"
    chmod +x "$stage/krss-server"
    # macOS 的 bsdtar 默认会把扩展属性写成 ._* AppleDouble 条目（更新器按白名单解包会拒绝）；
    # COPYFILE_DISABLE=1 + --no-xattrs 才只打真实文件。Linux 的 GNU tar 没有这些行为，保持原样。
    if [ "$(uname -s)" = "Darwin" ]; then
        COPYFILE_DISABLE=1 tar --no-xattrs -C "$stage" -czf "$OUT_DIR/krss-${VERSION}-linux-${arch}.tar.gz" krss-server dist
    else
        tar -C "$stage" -czf "$OUT_DIR/krss-${VERSION}-linux-${arch}.tar.gz" krss-server dist
    fi
    echo "packaged krss-${VERSION}-linux-${arch}.tar.gz"
done

# 3) checksums.txt + manifest.json（字段与后端自更新包约定一致，见设计稿 §3.2）。
python3 - "$OUT_DIR" "$VERSION" "$COMMIT" "$BUILD_TIME" "$CHANNEL" "$SCHEMA_VERSION" "$ARCHES" "$NOTES_FILE" <<'PY'
import hashlib
import json
import os
import sys

out_dir, version, commit, built_at, channel, schema, arches, notes_file = sys.argv[1:9]
notes = ""
if notes_file and os.path.isfile(notes_file):
    with open(notes_file, encoding="utf-8") as f:
        notes = f.read().strip()

assets = []
checksum_lines = []
for arch in arches.split():
    name = f"krss-{version}-linux-{arch}.tar.gz"
    path = os.path.join(out_dir, name)
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    assets.append({
        "arch": arch,
        "name": name,
        "size": os.path.getsize(path),
        "sha256": h.hexdigest(),
    })
    checksum_lines.append(f"{h.hexdigest()}  {name}")

with open(os.path.join(out_dir, "checksums.txt"), "w", encoding="utf-8") as f:
    f.write("\n".join(checksum_lines) + "\n")

manifest = {
    "channel": channel,
    "version": version,
    "commit": commit,
    "builtAt": built_at,
    "schemaVersion": int(schema),
    "assets": assets,
    "notes": notes,
}
with open(os.path.join(out_dir, "manifest.json"), "w", encoding="utf-8") as f:
    json.dump(manifest, f, ensure_ascii=False, indent=2)
    f.write("\n")
print(json.dumps(manifest, ensure_ascii=False, indent=2))
PY