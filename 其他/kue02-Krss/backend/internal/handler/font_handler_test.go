package handler_test

import (
	"bytes"
	"encoding/json"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/handler"
	"krss/backend/internal/service"
)

func newFontMultipart(t *testing.T, fileName string, content []byte) (*bytes.Buffer, string) {
	t.Helper()
	var buf bytes.Buffer
	w := multipart.NewWriter(&buf)
	fw, err := w.CreateFormFile("file", fileName)
	require.NoError(t, err)
	_, err = fw.Write(content)
	require.NoError(t, err)
	require.NoError(t, w.Close())
	return &buf, w.FormDataContentType()
}

func TestFontHandler_UploadListServeDelete(t *testing.T) {
	svc := service.NewFontService(t.TempDir())
	h := handler.NewFontHandler(svc)
	e := newTestEcho()
	h.RegisterRoutes(e)
	h.RegisterAPIRoutes(e.Group("/api"))

	fontBytes := append([]byte("wOF2"), make([]byte, 64)...)

	// 上传
	body, ct := newFontMultipart(t, "Inter.woff2", fontBytes)
	req := httptest.NewRequest(http.MethodPost, "/api/fonts", body)
	req.Header.Set("Content-Type", ct)
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusCreated, rec.Code)

	var saved service.LocalFont
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &saved))
	require.Equal(t, "Inter.woff2", saved.ID)

	// 列表
	req = httptest.NewRequest(http.MethodGet, "/api/fonts", nil)
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusOK, rec.Code)
	var listResp struct {
		Fonts []service.LocalFont `json:"fonts"`
	}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &listResp))
	require.Len(t, listResp.Fonts, 1)

	// 公开静态资源：带 Content-Type 与不可变缓存
	req = httptest.NewRequest(http.MethodGet, "/fonts/Inter.woff2", nil)
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusOK, rec.Code)
	require.Equal(t, "font/woff2", rec.Header().Get("Content-Type"))
	require.Contains(t, rec.Header().Get("Cache-Control"), "immutable")
	require.Equal(t, fontBytes, rec.Body.Bytes())

	// 不存在的字体 → 404
	req = httptest.NewRequest(http.MethodGet, "/fonts/nope.woff2", nil)
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusNotFound, rec.Code)

	// 删除 → 204
	req = httptest.NewRequest(http.MethodDelete, "/api/fonts/Inter.woff2", nil)
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusNoContent, rec.Code)

	// 再删 → 404
	req = httptest.NewRequest(http.MethodDelete, "/api/fonts/Inter.woff2", nil)
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusNotFound, rec.Code)
}

func TestFontHandler_UploadRejectsUnsupported(t *testing.T) {
	svc := service.NewFontService(t.TempDir())
	h := handler.NewFontHandler(svc)
	e := newTestEcho()
	h.RegisterAPIRoutes(e.Group("/api"))

	body, ct := newFontMultipart(t, "bad.woff2", []byte("plain text, not a font"))
	req := httptest.NewRequest(http.MethodPost, "/api/fonts", body)
	req.Header.Set("Content-Type", ct)
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusBadRequest, rec.Code)

	// 缺 file 字段
	req = httptest.NewRequest(http.MethodPost, "/api/fonts", bytes.NewBufferString(""))
	rec = httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}
