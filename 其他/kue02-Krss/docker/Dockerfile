# 构建参数由 .github/workflows/release.yml / docker-build.yml 传入；本地 docker build 不传时用默认值。
# 版本号不再写死在镜像里：config 包通过 -ldflags -X 注入，`krss-server --version` 输出 JSON 供校验。
ARG VERSION=1.4.6
ARG COMMIT=unknown
ARG BUILD_TIME=unknown
ARG CHANNEL=stable
# 官方插件签名公钥 JSON（非机密，发布流水线传 build-arg；为空则运行期不内置官方公钥）。
ARG OFFICIAL_SIGNING_KEYS_JSON=

# Stage 1: Frontend Builder
FROM oven/bun:1.3.14 AS frontend-builder
WORKDIR /app/frontend
COPY frontend/package.json frontend/bun.lock ./
RUN bun install --frozen-lockfile
COPY frontend/ ./
RUN bun run build

# Stage 2: Backend Builder
FROM golang:1.26.3 AS backend-builder
ARG VERSION
ARG COMMIT
ARG BUILD_TIME
ARG CHANNEL
ARG OFFICIAL_SIGNING_KEYS_JSON
WORKDIR /app
# 公共插件 SDK 是独立 module，backend 通过 replace ../sdk 引用，必须一并带入构建上下文
COPY sdk/ ./sdk/
COPY backend/go.mod backend/go.sum ./backend/
WORKDIR /app/backend
RUN go mod download
COPY backend/ ./
RUN CGO_ENABLED=0 GOOS=linux go build \
    -ldflags="-s -w \
      -X krss/backend/internal/config.AppVersion=${VERSION} \
      -X krss/backend/internal/config.AppCommit=${COMMIT} \
      -X krss/backend/internal/config.AppBuildTime=${BUILD_TIME} \
      -X krss/backend/internal/config.AppChannel=${CHANNEL} \
      -X 'krss/backend/internal/service.builtinOfficialSigningKeysJSON=${OFFICIAL_SIGNING_KEYS_JSON}'" \
    -v -o krss-server ./cmd/server/main.go

# Stage 3: Final Image
# 镜像只放「引导器 + 种子」：/app/seed/<VERSION>/{krss-server,dist,meta.env}。
# 运行中的版本由 entrypoint 拷到数据卷 data/versions/<版本>/，current 指针决定 exec 哪个。
FROM alpine:latest
ARG VERSION
ARG COMMIT
ARG BUILD_TIME
ARG CHANNEL
WORKDIR /app
RUN apk add --no-cache ca-certificates tzdata su-exec \
    && addgroup -g 1000 -S krss \
    && adduser -u 1000 -G krss -S -h /app krss

COPY --from=backend-builder /app/backend/krss-server /tmp/bake/krss-server
COPY --from=frontend-builder /app/frontend/dist /tmp/bake/dist
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
RUN set -eu; \
    SEED_DIR="/app/seed/${VERSION}"; \
    mkdir -p "$SEED_DIR" /app/data; \
    mv /tmp/bake/krss-server "$SEED_DIR/krss-server"; \
    mv /tmp/bake/dist "$SEED_DIR/dist"; \
    printf 'VERSION=%s\nCOMMIT=%s\nBUILD_TIME=%s\nCHANNEL=%s\n' \
      "${VERSION}" "${COMMIT}" "${BUILD_TIME}" "${CHANNEL}" > "$SEED_DIR/meta.env"; \
    chmod +x "$SEED_DIR/krss-server" /usr/local/bin/entrypoint.sh; \
    rm -rf /tmp/bake; \
    chown -R krss:krss /app

ENV KRSS_ADDR=:8090
ENV KRSS_DATA_DIR=/app/data
ENV KRSS_LOG_LEVEL=info
ENV TZ=Asia/Shanghai

EXPOSE 8090
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
