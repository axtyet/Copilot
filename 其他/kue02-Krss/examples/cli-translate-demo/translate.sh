#!/bin/sh
# cli-json 示例命令：翻译通道（contract = translate）。
#
# 宿主在每次调用时短生命周期拉起本脚本：
#   - 请求 JSON 从 stdin 读入，报文形状：
#       { "request": { "texts": [...], "targetLang": "...", "sourceLang": "..." },
#         "settings": { ...插件自己的 settings.json... } }
#   - 响应 JSON 写到 stdout：{ "texts": ["译文一", "译文二"] }
#     失败时可写 { "errorCode": "upstream_error", "error": "可读原因" }；
#     非零退出码 + stderr 也会被映射成结构化错误。
#
# 演示脚本不依赖 jq / python：待翻译文本数组经 {{texts}} 占位符作为 argv 传入
# （--texts '<json 数组>'），按输入 texts 条数逐条返回示例译文。

cat >/dev/null

texts_json=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --texts) texts_json="$2"; shift 2 ;;
    *) shift ;;
  esac
done

inner=$(printf '%s' "$texts_json" | sed 's/^\[//; s/\]$//')
if [ -z "$inner" ]; then
  n=0
else
  commas=$(printf '%s' "$inner" | tr -cd ',' | wc -c)
  n=$((commas + 1))
fi

out=""
i=0
while [ "$i" -lt "$n" ]; do
  if [ -n "$out" ]; then out="$out,"; fi
  out="$out\"示例译文 $((i + 1))\""
  i=$((i + 1))
done

printf '{"texts":[%s]}\n' "$out"
