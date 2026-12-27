#!/usr/bin/env bash
# 站点凭证 e2e 只读冒烟（Krss 统一站点凭证层 site.<site>.credentials）。
#
# 覆盖范围：
#   1. 服务层读写往返：保存账号 → 统一凭证层共享 → 视图读回 → 退出清理（假 Cookie，仅验链路）；
#   2. 公开只读接口可达性：不携带 Cookie 访问自身信息接口，验证未登录被正确拒绝；
#   3. 可选真实登录态解析：仅当环境变量提供真实 Cookie 时执行（见下），解析失败按失败处理；
#   4. 可选 --http：在临时数据目录 + 随机空闲端口起真实后端，走注册 → 401 拒绝 → PUT/GET 凭证 → 清理 的 API 链路。
#
# 环境变量（可选，不打印到日志）：
#   KRSS_SMOKE=1                          开启冒烟（脚本内部默认置 1）
#   KRSS_SMOKE_BILIBILI_COOKIE            B站真实 Cookie（登录态解析冒烟）
#   KRSS_SMOKE_ZHIHU_COOKIE               知乎真实 Cookie
#   KRSS_SMOKE_X_COOKIE                   X 真实 Cookie
#
# 约束：
#   - 只做只读上游请求与临时库读写；不收藏、不点赞、不写评论；
#   - Cookie 只输出长度与 sha1 指纹，绝不回显原文；
#   - 临时数据目录 / 进程全部在退出时清理，不占用 18328 预览端口，不碰既有数据目录。
#
# 用法：
#   scripts/smoke-site-credentials.sh [--http] [--help]
#
# 退出码：0 全部通过；1 断言/上游失败；2 环境或用法错误。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BACKEND_DIR="${ROOT}/backend"

WORK_DIR=""
SERVER_PID=""
SERVER_PORT=""

cleanup() {
  if [ -n "${SERVER_PID}" ] && kill -0 "${SERVER_PID}" 2>/dev/null; then
    kill "${SERVER_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
  fi
  if [ -n "${WORK_DIR}" ] && [ -d "${WORK_DIR}" ]; then
    rm -rf "${WORK_DIR}"
  fi
}
trap cleanup EXIT

log() { printf '[smoke] %s\n' "$*"; }

pick_free_port() {
  # 随机空闲端口；显式避开 18328 预览服务端口。
  python3 - <<'PY'
import socket, sys
for _ in range(20):
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    if port != 18328:
        print(port)
        sys.exit(0)
sys.exit(1)
PY
}

run_go_smoke() {
  log "运行 Go 服务层 / 公开只读冒烟（go test -tags smoke）"
  cd "${BACKEND_DIR}"
  KRSS_SMOKE=1 go test -tags smoke ./internal/service/ \
    -run 'TestSiteCredentialSmoke' -v -count=1
}

run_http_smoke() {
  log "起临时后端做 API 链路冒烟（临时数据目录 + 随机端口）"
  WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/krss-cred-smoke.XXXXXX")"
  SERVER_PORT="$(pick_free_port)"
  local server_bin="${WORK_DIR}/krss-server"
  local data_dir="${WORK_DIR}/data"
  mkdir -p "${data_dir}"

  log "构建后端二进制：${server_bin}"
  ( cd "${BACKEND_DIR}" && go build -o "${server_bin}" ./cmd/server )

  log "启动后端 127.0.0.1:${SERVER_PORT}（数据目录 ${data_dir}）"
  KRSS_DATA_DIR="${data_dir}" \
  KRSS_ADDR="127.0.0.1:${SERVER_PORT}" \
  KRSS_LOG_LEVEL=warn \
  "${server_bin}" >>"${WORK_DIR}/server.log" 2>&1 &
  SERVER_PID=$!

  local base="http://127.0.0.1:${SERVER_PORT}"
  local ready=0
  for _ in $(seq 1 30); do
    if curl -sS -m 2 -o /dev/null "${base}/api/auth/status" 2>/dev/null; then
      ready=1
      break
    fi
    sleep 1
  done
  if [ "${ready}" -ne 1 ]; then
    log "后端 30s 内未就绪，日志：${WORK_DIR}/server.log"
    exit 1
  fi

  # 首跑注册临时账号（dev / dev@example.com，密码仅本次临时库使用）。
  local register_body
  register_body="$(jq -n \
    --arg u dev --arg n Dev --arg e dev@example.com --arg p 'smoke-dev-pass-123' \
    '{username:$u, nickname:$n, email:$e, password:$p}')"
  local register_resp
  register_resp="$(curl -sS -m 5 -X POST "${base}/api/auth/register" \
    -H 'Content-Type: application/json' -d "${register_body}")"
  local token
  token="$(printf '%s' "${register_resp}" | jq -r '.token // empty')"
  if [ -z "${token}" ]; then
    log "注册失败：${register_resp}（日志：${WORK_DIR}/server.log）"
    exit 1
  fi

  # 未带登录态访问凭证接口应被拒绝（401）。
  local unauth_code
  unauth_code="$(curl -sS -m 5 -o /dev/null -w '%{http_code}' "${base}/api/site-credentials/bilibili")"
  if [ "${unauth_code}" != "401" ]; then
    log "未登录访问凭证接口预期 401，实际 HTTP ${unauth_code}"
    exit 1
  fi
  log "未登录访问凭证接口被拒绝：HTTP ${unauth_code}"

  # 保存一条明确标记为假的 Cookie（仅验 API 读写链路，不打真实站点）。
  local fake_cookie="smoke-fake-cookie-do-not-send-to-real-site"
  local put_body
  put_body="$(jq -n --arg c "${fake_cookie}" --arg l smoke '{cookie:$c, label:$l}')"
  curl -sS -m 5 -X PUT "${base}/api/site-credentials/bilibili" \
    -H "Authorization: Bearer ${token}" -H 'Content-Type: application/json' \
    -d "${put_body}" >/dev/null

  local view
  view="$(curl -sS -m 5 "${base}/api/site-credentials/bilibili" \
    -H "Authorization: Bearer ${token}")"
  local configured cookie_roundtrip
  configured="$(printf '%s' "${view}" | jq -r '.configured')"
  cookie_roundtrip="$(printf '%s' "${view}" | jq -r '.cookie')"
  if [ "${configured}" != "true" ] || [ "${cookie_roundtrip}" != "${fake_cookie}" ]; then
    log "凭证往返校验失败：${view}（日志：${WORK_DIR}/server.log）"
    exit 1
  fi
  log "API 凭证往返通过：configured=${configured} cookie 长度=${#fake_cookie}"

  # 清空凭证（PUT 空 cookie = 退出），再确认视图未配置。
  curl -sS -m 5 -X PUT "${base}/api/site-credentials/bilibili" \
    -H "Authorization: Bearer ${token}" -H 'Content-Type: application/json' \
    -d '{"cookie":""}' >/dev/null
  view="$(curl -sS -m 5 "${base}/api/site-credentials/bilibili" \
    -H "Authorization: Bearer ${token}")"
  configured="$(printf '%s' "${view}" | jq -r '.configured')"
  if [ "${configured}" != "false" ]; then
    log "清空后凭证仍处于配置态：${view}"
    exit 1
  fi
  log "API 凭证清空通过：configured=${configured}"
}

MODE="go"
for arg in "$@"; do
  case "${arg}" in
    --http) MODE="http" ;;
    -h|--help)
      grep '^#' "$0" | sed 's/^# \?//'
      exit 0
      ;;
    *)
      log "未知参数：${arg}"
      exit 2
      ;;
  esac
done

run_go_smoke
if [ "${MODE}" = "http" ]; then
  run_http_smoke
fi

log "站点凭证冒烟全部通过"
