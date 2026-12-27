.PHONY: test gen lint build cover clean docs swagger

test:
	go test ./... -race -v

gen:
	go generate ./...

lint:
	golangci-lint run

build:
	go build -o krss-server ./cmd/server

cover:
	go test ./... -coverprofile=coverage.out
	go tool cover -html=coverage.out

clean:
	rm -f krss-server coverage.out
	find . -name "mock_*.go" -type f -delete

# 重新生成 OpenAPI 文档（backend/docs 下的 docs.go / swagger.json / swagger.yaml）。
#
# 关键参数（缺任一个 swag 都会报错中止、且不写 swagger.json）：
#   -g cmd/server/main.go   入口文件不在仓库根目录，省略时 swag 默认找 ./main.go 会报 no such file。
#   --parseDependency       跟随依赖导入解析类型。model.ProxyOverrideConfig / model.MCPFieldMapping
#                           定义在本地 replace 的 sdk/model 包（go.mod: ../sdk）；不带这个标记时
#                           swag 只扫主包，解析不到这些类型，报 cannot find type definition。
#   --parseInternal         解析主模块内部包的类型定义。
#
# 依赖 swag CLI（同 mockgen / golangci-lint 一样需在 PATH 上，PATH="$HOME/go/bin:$PATH"）；
# 本机安装 v1.16.4，go.mod 锁定 swag v1.16.6，patch 级差异不影响生成。
docs:
	swag init -g cmd/server/main.go -o docs --parseDependency --parseInternal

swagger: docs
