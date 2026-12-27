package handler_test

import (
	"encoding/json"
	"net/http"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/handler"
	"krss/backend/internal/service"
	"krss/backend/internal/service/mock"
)

func TestProxyRuleHandler_ListMasksPassword(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	rules := mock.NewMockProxyRuleService(ctrl)
	rules.EXPECT().List(gomock.Any()).Return([]model.ProxyRule{{
		ID:        1,
		Pattern:   "*.example.com",
		Mode:      model.ProxyRuleModeProxy,
		Config:    &model.ProxyOverrideConfig{Type: "http", Host: "10.0.0.2", Port: 8080, Password: "secret"},
		Enabled:   true,
		SortOrder: 2,
		CreatedAt: time.Now(),
		UpdatedAt: time.Now(),
	}}, nil)

	h := handler.NewProxyRuleHandler(rules)
	e := newTestEcho()
	req := newJSONRequest(http.MethodGet, "/proxy/rules", nil)
	c, rec := newTestContext(e, req)

	require.NoError(t, h.List(c))
	require.Equal(t, http.StatusOK, rec.Code)
	require.NotContains(t, rec.Body.String(), "secret")
	require.Contains(t, rec.Body.String(), "example.com")

	var body []map[string]interface{}
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &body))
	require.Len(t, body, 1)
	require.Equal(t, "*.example.com", body[0]["pattern"])
	// snowflake id 必须按字符串返回，避免 JS Number 精度丢失
	require.Equal(t, "1", body[0]["id"])
}

func TestProxyRuleHandler_CreateValidation(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	rules := mock.NewMockProxyRuleService(ctrl)
	rules.EXPECT().Create(gomock.Any(), gomock.Any()).Return(model.ProxyRule{}, service.ErrInvalidRulePattern)

	h := handler.NewProxyRuleHandler(rules)
	e := newTestEcho()
	req := newJSONRequest(http.MethodPost, "/proxy/rules", map[string]interface{}{
		"pattern": "bad/path",
		"mode":    "direct",
	})
	c, rec := newTestContext(e, req)

	require.NoError(t, h.Create(c))
	require.Equal(t, http.StatusBadRequest, rec.Code)
	require.Contains(t, rec.Body.String(), "invalid pattern")
}

func TestProxyRuleHandler_Delete(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	rules := mock.NewMockProxyRuleService(ctrl)
	rules.EXPECT().Delete(gomock.Any(), int64(9)).Return(nil)

	h := handler.NewProxyRuleHandler(rules)
	e := newTestEcho()
	req := newJSONRequest(http.MethodDelete, "/proxy/rules/9", nil)
	c, rec := newTestContext(e, req)
	setPathParams(c, map[string]string{"id": "9"})

	require.NoError(t, h.Delete(c))
	require.Equal(t, http.StatusNoContent, rec.Code)
}
