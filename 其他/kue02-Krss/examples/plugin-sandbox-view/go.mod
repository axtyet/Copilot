// 最小示例：在 Krss 仓内联调时用 replace 指向本机 sdk/（与 backend/go.mod 同口径）；
// 拷出去做独立插件时删掉这一行，正常 go get 已发版 SDK 即可。
module plugin-sandbox-view

go 1.25.5

require (
	github.com/kue02/krss/sdk v0.0.0
	github.com/stretchr/testify v1.12.1
)

require go.yaml.in/yaml/v3 v3.0.5 // indirect

replace github.com/kue02/krss/sdk => ../../sdk
