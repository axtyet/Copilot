package http

import (
	nethttp "net/http"
	"os"
	"path"
	"path/filepath"
	"strings"

	"github.com/labstack/echo/v4"

	"krss/backend/pkg/logger"
)

// RegisterStaticHook 在静态资源兜底之前尝试处理一个匿名请求：handled=true 表示已响应（成功或错误）。
type RegisterStaticHook func(c echo.Context) (handled bool, err error)

func registerStatic(e *echo.Echo, dir string) {
	registerStaticWithHooks(e, dir, nil, nil)
}

// registerStaticWithHooks 注册兜底路由：
//   - GET/HEAD：公开只读路由 hook → 需鉴权 API 路由 hook → 静态资源 / SPA；
//   - 其余方法（POST/PUT/PATCH/DELETE/OPTIONS）：只走需鉴权 API 路由 hook，未命中直接 404，
//     不再回落到 SPA 200（也不允许插件用非 GET 方法处理匿名公开面）。
func registerStaticWithHooks(e *echo.Echo, dir string, publicHook, apiHook RegisterStaticHook) {
	var static echo.HandlerFunc
	if dir != "" {
		indexPath := filepath.Join(dir, "index.html")
		info, err := os.Stat(indexPath)
		if err != nil || info.IsDir() {
			logger.Warn("static index missing", "module", "http", "action", "request", "resource", "http", "result", "failed", "path", indexPath)
		} else {
			logger.Info("static assets enabled", "module", "http", "action", "request", "resource", "http", "result", "ok", "dir", dir)
			static = makeStaticHandler(dir, indexPath)
		}
	}
	if static == nil && publicHook == nil && apiHook == nil {
		return
	}
	fallback := func(c echo.Context) error {
		if publicHook != nil {
			if handled, err := publicHook(c); handled {
				return err
			}
		}
		if apiHook != nil {
			if handled, err := apiHook(c); handled {
				return err
			}
		}
		if static == nil {
			return echo.ErrNotFound
		}
		return static(c)
	}
	e.GET("/*", fallback)
	e.HEAD("/*", fallback)
	if apiHook != nil {
		apiOnly := func(c echo.Context) error {
			if handled, err := apiHook(c); handled {
				return err
			}
			return echo.ErrNotFound
		}
		for _, method := range []string{nethttp.MethodPost, nethttp.MethodPut, nethttp.MethodPatch, nethttp.MethodDelete, nethttp.MethodOptions} {
			e.Add(method, "/*", apiOnly)
		}
	}
}

func makeStaticHandler(dir, indexPath string) echo.HandlerFunc {
	fileServer := nethttp.FileServer(nethttp.Dir(dir))
	return func(c echo.Context) error {
		requestPath := c.Request().URL.Path
		if requestPath == "/api" || strings.HasPrefix(requestPath, "/api/") {
			return echo.ErrNotFound
		}
		if requestPath == "/" {
			setStaticHeaders(c.Response().Header(), "index.html")
			logger.Debug("static index served", "module", "http", "action", "fetch", "resource", "http", "result", "ok", "path", requestPath)
			return c.File(indexPath)
		}

		cleanPath := strings.TrimPrefix(path.Clean(requestPath), "/")
		if cleanPath == "." || cleanPath == "" {
			setStaticHeaders(c.Response().Header(), "index.html")
			return c.File(indexPath)
		}

		candidate := filepath.Join(dir, cleanPath)
		fileInfo, err := os.Stat(candidate)
		if err == nil && !fileInfo.IsDir() {
			setStaticHeaders(c.Response().Header(), cleanPath)
			logger.Debug("static file served", "module", "http", "action", "fetch", "resource", "http", "result", "ok", "path", requestPath)
			fileServer.ServeHTTP(c.Response(), c.Request())
			return nil
		}

		if shouldBypassSPA(cleanPath) {
			logger.Debug("static asset missing", "module", "http", "action", "fetch", "resource", "http", "result", "failed", "path", requestPath)
			return echo.ErrNotFound
		}

		setStaticHeaders(c.Response().Header(), "index.html")
		logger.Debug("static fallback", "module", "http", "action", "fetch", "resource", "http", "result", "ok", "path", requestPath)
		return c.File(indexPath)
	}
}

func shouldBypassSPA(cleanPath string) bool {
	if strings.HasPrefix(cleanPath, "assets/") {
		return true
	}
	return path.Ext(cleanPath) != ""
}

func setStaticHeaders(header nethttp.Header, cleanPath string) {
	switch cleanPath {
	case "index.html", "sw.js", "manifest.webmanifest":
		header.Set("Cache-Control", "no-cache")
	}
}
