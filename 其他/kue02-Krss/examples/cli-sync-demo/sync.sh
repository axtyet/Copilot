#!/bin/sh
# cli-json 示例命令：同步源通道（contract = sync）。
#
# 宿主在每次同步调用时短生命周期拉起本脚本：
#   - 请求 JSON 从 stdin 读入，报文形状：
#       { "request": { "op": "feeds", "iconHashes": {...} },
#         "settings": { ...插件自己的 settings.json... } }
#   - 响应 JSON 写到 stdout：既有 SyncResponse 契约，本示例返回空订阅清单：
#       { "op": "feeds", "feeds": { "feeds": [] } }
#
# 失败时两种等价形状任选其一：
#   - 契约结构化错误：{ "error": { "code": "rate_limited", "message": "可读原因" } }
#   - 扁平错误：       { "errorCode": "upstream_error", "error": "可读原因" }
# 非零退出码 + stderr 也会被映射成错误。
#
# 演示脚本不依赖 jq / python，也不解析 stdin 载荷。

cat >/dev/null

printf '{"op":"feeds","feeds":{"feeds":[]}}\n'
