#!/bin/sh
# Krss 容器引导器（设计稿 docs/dev/design-更新通道-v1.md §1.4 / §3.4）。
#
# 镜像里只放「引导器 + 种子」：/app/seed/<版本>/{krss-server,dist,meta.env}。
# 运行本体在数据卷：data/versions/<版本>/{krss-server,dist}，由 data/current 文本指针决定 exec 哪个。
#   - 没有 .selfmanaged：current 始终 = 镜像种子（镜像即真相，Watchtower 换镜像即换版本）
#   - 有 .selfmanaged：只认 current（软件内更新接管）；current 无效时回退镜像种子自愈
#   - 有 update-pending.env：ATTEMPT=0 说明第一次拉起新版本（0→1）；ATTEMPT>=1 说明上一轮没起来，
#     回滚 current=FROM，并用更新前的 DB 备份恢复 krss.db（否则旧二进制会被 schema 守卫拒绝，死循环）
set -eu

DATA_DIR="${KRSS_DATA_DIR:-/app/data}"
DB_PATH="${KRSS_DB_PATH:-$DATA_DIR/krss.db}"
SEED_ROOT="/app/seed"
VERSIONS_DIR="$DATA_DIR/versions"
CURRENT_FILE="$DATA_DIR/current"
PENDING_FILE="$DATA_DIR/update-pending.env"
RESULT_FILE="$DATA_DIR/update-result.env"
MARKER_FILE="$DATA_DIR/.selfmanaged"

log() { echo "[entrypoint] $*"; }

# 读 KEY=value 环境文件的某个键（不用 source，避免执行卷里被改过的文件）。
# 文件不存在或键缺失时返回空串。
read_env() {
    if [ ! -f "$1" ]; then
        return 0
    fi
    sed -n "s/^$2=//p" "$1" | tail -n 1
}

# 版本目录是否完整可用（目录名不含路径分隔符、二进制可执行、前端入口存在）。
version_ok() {
    if [ -z "${1:-}" ]; then
        return 1
    fi
    case "$1" in
        .*|*/*|*..*)
            return 1
            ;;
    esac
    if [ ! -x "$VERSIONS_DIR/$1/krss-server" ]; then
        return 1
    fi
    if [ ! -f "$VERSIONS_DIR/$1/dist/index.html" ]; then
        return 1
    fi
    return 0
}

# 原子写 current 指针（写临时文件再 rename，避免半截文件）。
set_current() {
    printf '%s\n' "$1" > "$CURRENT_FILE.tmp"
    mv -f "$CURRENT_FILE.tmp" "$CURRENT_FILE"
    chown krss:krss "$CURRENT_FILE" 2>/dev/null || true
}

# 写上次更新结果（UI 读它显示「已回滚」等原因）。键与后端自更新包约定一致。
write_result() {
    {
        echo "RESULT=$1"
        echo "FROM=$2"
        echo "TO=$3"
        echo "REASON=$4"
        echo "BACKUP=$5"
        echo "UPDATED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    } > "$RESULT_FILE.tmp"
    mv -f "$RESULT_FILE.tmp" "$RESULT_FILE"
    chown krss:krss "$RESULT_FILE" 2>/dev/null || true
}

# 把镜像种子拷进数据卷（缺失或残缺时，整体 rename 原子落位）。
install_seed() {
    target="$VERSIONS_DIR/$SEED_VERSION"
    if version_ok "$SEED_VERSION"; then
        return 0
    fi
    tmp="$VERSIONS_DIR/.seed-$$"
    rm -rf "$tmp"
    mkdir -p "$tmp"
    cp -a "$SEED_DIR/krss-server" "$tmp/krss-server"
    cp -a "$SEED_DIR/dist" "$tmp/dist"
    if [ -f "$SEED_DIR/meta.env" ]; then
        cp -a "$SEED_DIR/meta.env" "$tmp/meta.env"
    fi
    chmod +x "$tmp/krss-server"
    rm -rf "$target"
    mv "$tmp" "$target"
    chown -R krss:krss "$target" 2>/dev/null || true
    log "installed seed $SEED_VERSION -> versions/$SEED_VERSION"
}

# 更新前数据库备份（VACUUM INTO 的一致性快照）恢复到 DB_PATH：先删 -wal/-shm/-journal，
# 拷到临时文件后 rename，保证不会留下半个库文件。
restore_db() {
    backup="$1"
    db="$2"
    if [ -z "$backup" ] || [ ! -f "$backup" ]; then
        log "warning: database backup missing ($backup); database left as is"
        return 1
    fi
    mkdir -p "$(dirname "$db")"
    tmp="${db}.restore-$$"
    cp "$backup" "$tmp"
    rm -f "${db}-wal" "${db}-shm" "${db}-journal"
    mv -f "$tmp" "$db"
    chown krss:krss "$db" 2>/dev/null || true
    log "restored database from $backup"
    return 0
}

# 回滚：current 指回旧版本（旧版本不可用则回退镜像种子），恢复 DB 备份，写结果，删 pending。
do_rollback() {
    r_from="$1"
    r_to="$2"
    r_backup="$3"
    r_db="$4"
    fallback="$r_from"
    if ! version_ok "$fallback"; then
        install_seed
        fallback="$SEED_VERSION"
    fi
    set_current "$fallback"
    restore_db "$r_backup" "$r_db" || true
    write_result "rolled_back" "$r_from" "$r_to" "new version failed to start" "$r_backup"
    rm -f "$PENDING_FILE"
    log "rolled back to $fallback"
}

# 版本目录只留 current + 最近 2 个其它版本（与后端自更新的 prune 口径一致）。
# 处于切换中（pending 存在）时不动，避免删掉回滚目标。
prune_old_versions() {
    keep="$1"
    if [ -f "$PENDING_FILE" ]; then
        return 0
    fi
    keep_others=2
    others=0
    for d in $(ls -1dt "$VERSIONS_DIR"/*/ 2>/dev/null || true); do
        name=$(basename "$d")
        case "$name" in
            .*)
                continue
                ;;
        esac
        if [ "$name" = "$keep" ]; then
            continue
        fi
        others=$((others + 1))
        if [ "$others" -gt "$keep_others" ]; then
            rm -rf "$VERSIONS_DIR/$name"
            log "pruned old version $name"
        fi
    done
}

# 1. 数据目录属主修正（沿用旧镜像的 root → krss 迁移逻辑）。
mkdir -p "$DATA_DIR" "$VERSIONS_DIR" "$DATA_DIR/backups"
RUN_AS_ROOT=0
if [ "$(id -u)" = "0" ]; then
    RUN_AS_ROOT=1
    if [ "$(stat -c '%u' "$DATA_DIR" 2>/dev/null)" != "$(id -u krss)" ]; then
        chown -R krss:krss "$DATA_DIR"
    fi
    chown krss:krss "$DATA_DIR" "$VERSIONS_DIR" "$DATA_DIR/backups"
fi

# 2. 找镜像里烤进去的种子目录（/app/seed/<版本>）。
SEED_VERSION=""
SEED_DIR=""
for d in "$SEED_ROOT"/*; do
    if [ -x "$d/krss-server" ] && [ -d "$d/dist" ]; then
        SEED_VERSION=$(basename "$d")
        SEED_DIR="$d"
        break
    fi
done
if [ -z "$SEED_VERSION" ]; then
    log "error: no seed directory found under $SEED_ROOT"
    exit 1
fi

# 3. 处理未完成的更新（见文件头）。
if [ -f "$PENDING_FILE" ]; then
    p_from=$(read_env "$PENDING_FILE" FROM)
    p_to=$(read_env "$PENDING_FILE" TO)
    p_attempt=$(read_env "$PENDING_FILE" ATTEMPT)
    p_backup=$(read_env "$PENDING_FILE" BACKUP)
    p_db=$(read_env "$PENDING_FILE" DB)
    if [ -z "$p_db" ]; then
        p_db="$DB_PATH"
    fi
    case "$p_attempt" in
        ''|*[!0-9]*)
            p_attempt=0
            ;;
    esac

    if [ "$p_attempt" -eq 0 ]; then
        if version_ok "$p_to"; then
            # 第一次拉起新版本：记一次尝试（ATTEMPT 0→1），新版本起不来就由下一轮回滚。
            {
                echo "FROM=$p_from"
                echo "TO=$p_to"
                echo "ATTEMPT=1"
                echo "BACKUP=$p_backup"
                echo "DB=$p_db"
            } > "$PENDING_FILE.tmp"
            mv -f "$PENDING_FILE.tmp" "$PENDING_FILE"
            chown krss:krss "$PENDING_FILE" 2>/dev/null || true
            set_current "$p_to"
            log "booting new version $p_to (attempt 1)"
        else
            log "pending target '$p_to' is not a valid version directory; rolling back immediately"
            do_rollback "$p_from" "$p_to" "$p_backup" "$p_db"
        fi
    else
        log "update to $p_to failed to boot (attempt $p_attempt); rolling back to $p_from"
        do_rollback "$p_from" "$p_to" "$p_backup" "$p_db"
    fi
fi

# 4. 根据「镜像种子 / current」决定要启动的版本。
install_seed

if [ -f "$MARKER_FILE" ]; then
    cur=""
    if [ -f "$CURRENT_FILE" ]; then
        cur=$(tr -d '[:space:]' < "$CURRENT_FILE")
    fi
    if ! version_ok "$cur"; then
        log "current pointer invalid ('$cur'); self-heal to seed $SEED_VERSION"
        set_current "$SEED_VERSION"
        cur="$SEED_VERSION"
    fi
else
    # 没用过软件内更新：镜像即真相，current 始终跟随镜像种子（Watchtower 兼容）。
    set_current "$SEED_VERSION"
    cur="$SEED_VERSION"
fi

# 5. 清理旧版本目录（保留 current + 最近 2 个），然后启动。
prune_old_versions "$cur"

export KRSS_STATIC_DIR="$VERSIONS_DIR/$cur/dist"
export KRSS_UPDATE_MODE="managed"
export KRSS_DATA_DIR="$DATA_DIR"
log "starting Krss $cur (update_mode=$KRSS_UPDATE_MODE, static_dir=$KRSS_STATIC_DIR)"
if [ "$RUN_AS_ROOT" = "1" ]; then
    exec su-exec krss "$VERSIONS_DIR/$cur/krss-server"
fi
exec "$VERSIONS_DIR/$cur/krss-server"