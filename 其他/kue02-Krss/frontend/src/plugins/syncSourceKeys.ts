/**
 * 同步源新增订阅路由策略查询键。
 *
 * 策略（是否由同步源插件接管、是否允许嵌套文件夹、可填字段等）由后端按插件启用状态 /
 * 设置开关实时计算；插件设置保存、启停插件后需失效该键让新增订阅页重拉。
 * 单独放纯常量模块，避免设置页反向订阅 hook 文件时带入接口层与 QueryClient。
 */
export const SYNC_ADD_POLICY_QUERY_KEY = ["sync-source-add-policy"] as const;
