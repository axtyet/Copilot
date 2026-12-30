package service

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service/mcp"
)

// MCP 出站工具的插件扩展合并（mcp.tool）。
//
// 内置工具在 mcp_outbound_tools.go；这里把已启用且已授权插件声明的工具合并进 tools/list，
// tools/call 按带前缀名路由到插件。桥接未装配（pluginExtBridge() == nil）时原行为零变化。

// pluginReadOnlyHint 插件工具默认按只读提示声明；插件若有写意图，应在描述里说明并由用户授权。
var pluginReadOnlyHint = map[string]any{
	"readOnlyHint":    true,
	"destructiveHint": false,
	"idempotentHint":  true,
	"openWorldHint":   false,
}

// appendPluginTools 把插件工具追加进出站工具清单。
func (s *mcpOutboundService) appendPluginTools(ctx context.Context, tools []MCPToolDescriptor) []MCPToolDescriptor {
	bridge := pluginExtBridge()
	if bridge == nil {
		return tools
	}
	for _, entry := range bridge.MCPTools(ctx) {
		desc := entry.Desc
		tools = append(tools, MCPToolDescriptor{
			Name:        pluginMCPToolKey(entry.PluginID, desc.ID),
			Title:       desc.Label,
			Description: desc.Description,
			InputSchema: desc.InputSchema,
			Annotations: pluginReadOnlyHint,
		})
	}
	return tools
}

// callPluginTool 尝试按带前缀名路由到插件工具；返回 (结果, 是否已路由, 错误)。
// 工具未注册（ErrPluginCapabilityUnknown）时 ok=false，交由内置工具链路兜底。
func (s *mcpOutboundService) callPluginTool(ctx context.Context, name string, args map[string]any) (mcp.CallToolResult, bool, error) {
	bridge := pluginExtBridge()
	if bridge == nil {
		return mcp.CallToolResult{}, false, nil
	}
	result, err := bridge.MCPCall(ctx, name, args)
	if err != nil {
		if errors.Is(err, ErrPluginCapabilityUnknown) {
			return mcp.CallToolResult{}, false, nil
		}
		return mcp.CallToolResult{}, true, err
	}
	return pluginMCPToolResultToMCP(result), true, nil
}

// pluginMCPToolResultToMCP 把 SDK 工具结果映射成出站 MCP 结果（结构化内容 + 文本兜底）。
func pluginMCPToolResultToMCP(result plugin.MCPToolResult) mcp.CallToolResult {
	payload, _ := json.Marshal(result)
	out := mcp.CallToolResult{
		StructuredContent: payload,
		Content:           make([]mcp.Content, 0, 1),
	}
	if len(result.Content) > 0 {
		for _, item := range result.Content {
			raw, _ := json.Marshal(item)
			out.Content = append(out.Content, mcp.Content{Type: "text", Text: string(raw)})
		}
	} else {
		text := result.Error
		if text == "" {
			text = string(payload)
		}
		out.Content = append(out.Content, mcp.Content{Type: "text", Text: text})
	}
	return out
}
