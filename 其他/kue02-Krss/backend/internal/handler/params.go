package handler

import (
	"strconv"
	"strings"

	"github.com/labstack/echo/v4"
)

func parseIDParam(c echo.Context, name string) (int64, error) {
	return strconv.ParseInt(c.Param(name), 10, 64)
}

func isValidContentType(t string) bool {
	return t == "article" || t == "picture" || t == "notification" || t == "social" || t == "video" || t == "podcast"
}

// parseContentTypeFilter 归一化请求里的 contentType：
//   - 空值 / 一级「全部视图」allview → (nil, true)：不按内容类型过滤（全部内容类型）。
//     allview 是前端新增的一级视图，后端把它等价于「不传 contentType」，绝不进入 recommended 分支。
//   - 合法内容类型 → (&trimmed, true)。
//   - 其它值 → (nil, false)：由调用方回 400。
//
// 抽成纯函数避免各入口重复同一段条件判断。
func parseContentTypeFilter(raw string) (*string, bool) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" || trimmed == "allview" {
		return nil, true
	}
	if !isValidContentType(trimmed) {
		return nil, false
	}
	return &trimmed, true
}
