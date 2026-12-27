// 第三方最小示例模板：不看宿主源码，只依赖 SDK 即可写完、编译、打包、上传。
//
// 本地联调（改 SDK 想即时生效时）：在插件目录旁建一份 go.work，把 SDK 指到本机
// Krss 仓的 sdk/ 目录（模板见官方插件仓 go.work.example）；SDK 已发版，正常 go get 即可。
module hello-menu

go 1.25.5

require (
	github.com/kue02/krss/sdk v0.1.3
	github.com/stretchr/testify v1.12.1
)

require go.yaml.in/yaml/v3 v3.0.5 // indirect
