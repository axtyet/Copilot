package handler

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

type stubCommentService struct {
	service.PluginService
	comments         func(ctx context.Context, id int64, req service.CommentQuery) (*service.CommentsResult, error)
	replies          func(ctx context.Context, id int64, req service.CommentReplyQuery) (*service.CommentsResult, error)
	favoriteComments func(ctx context.Context, id int64, req service.CommentQuery) (*service.CommentsResult, error)
	favoriteReplies  func(ctx context.Context, id int64, req service.CommentReplyQuery) (*service.CommentsResult, error)
}

func (s *stubCommentService) EntryComments(ctx context.Context, id int64, req service.CommentQuery) (*service.CommentsResult, error) {
	if s.comments != nil {
		return s.comments(ctx, id, req)
	}
	return &service.CommentsResult{Available: false, Items: []plugin.CommentItem{}}, nil
}

func (s *stubCommentService) EntryCommentReplies(ctx context.Context, id int64, req service.CommentReplyQuery) (*service.CommentsResult, error) {
	if s.replies != nil {
		return s.replies(ctx, id, req)
	}
	return &service.CommentsResult{Available: false, Items: []plugin.CommentItem{}}, nil
}

func (s *stubCommentService) FavoriteComments(ctx context.Context, id int64, req service.CommentQuery) (*service.CommentsResult, error) {
	if s.favoriteComments != nil {
		return s.favoriteComments(ctx, id, req)
	}
	return &service.CommentsResult{Available: false, Items: []plugin.CommentItem{}}, nil
}

func (s *stubCommentService) FavoriteCommentReplies(ctx context.Context, id int64, req service.CommentReplyQuery) (*service.CommentsResult, error) {
	if s.favoriteReplies != nil {
		return s.favoriteReplies(ctx, id, req)
	}
	return &service.CommentsResult{Available: false, Items: []plugin.CommentItem{}}, nil
}

func newCommentServer(svc service.PluginService) *echo.Echo {
	e := echo.New()
	NewPluginHandler(svc).RegisterRoutes(e.Group("/api"))
	return e
}

func postComment(t *testing.T, e *echo.Echo, path, body string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(http.MethodPost, path, strings.NewReader(body))
	req.Header.Set(echo.HeaderContentType, echo.MIMEApplicationJSON)
	rec := httptest.NewRecorder()
	e.ServeHTTP(rec, req)
	return rec
}

func TestCommentHandler_Comments200(t *testing.T) {
	svc := &stubCommentService{
		comments: func(_ context.Context, id int64, req service.CommentQuery) (*service.CommentsResult, error) {
			require.Equal(t, int64(1), id)
			require.Equal(t, "hot", req.Sort)
			return &service.CommentsResult{
				Available: true,
				Provider:  &service.CommentProviderSummary{PluginID: "p", ID: "bilibili", Label: "B 站评论"},
				Sorts:     []string{"hot", "new"},
				Items:     []plugin.CommentItem{},
				HasMore:   false,
				Sort:      "hot",
			}, nil
		},
	}
	e := newCommentServer(svc)
	rec := postComment(t, e, "/api/entries/1/comments", `{"sort":"hot","cursor":""}`)
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), `"provider":{"pluginId":"p","id":"bilibili","label":"B 站评论"}`)
	require.Contains(t, rec.Body.String(), `"sorts":["hot","new"]`)
	require.Contains(t, rec.Body.String(), `"available":true`)
}

func TestCommentHandler_Replies200(t *testing.T) {
	svc := &stubCommentService{
		replies: func(_ context.Context, _ int64, req service.CommentReplyQuery) (*service.CommentsResult, error) {
			require.Equal(t, "c1", req.RootID)
			return &service.CommentsResult{Available: true, Items: []plugin.CommentItem{}, HasMore: false}, nil
		},
	}
	e := newCommentServer(svc)
	rec := postComment(t, e, "/api/entries/1/comments/replies", `{"rootId":"c1"}`)
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), `"available":true`)
}

func TestCommentHandler_非法ID400(t *testing.T) {
	svc := &stubCommentService{}
	e := newCommentServer(svc)
	rec := postComment(t, e, "/api/entries/abc/comments", `{}`)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestCommentHandler_游标超长400(t *testing.T) {
	svc := &stubCommentService{}
	e := newCommentServer(svc)
	long := strings.Repeat("a", 4097)
	rec := postComment(t, e, "/api/entries/1/comments", `{"cursor":"`+long+`"}`)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestCommentHandler_排序超长400(t *testing.T) {
	svc := &stubCommentService{}
	e := newCommentServer(svc)
	long := strings.Repeat("a", 33)
	rec := postComment(t, e, "/api/entries/1/comments", `{"sort":"`+long+`"}`)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestCommentHandler_根ID超长400(t *testing.T) {
	svc := &stubCommentService{}
	e := newCommentServer(svc)
	long := strings.Repeat("a", 257)
	rec := postComment(t, e, "/api/entries/1/comments/replies", `{"rootId":"`+long+`"}`)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestCommentHandler_条目不存在404(t *testing.T) {
	svc := &stubCommentService{
		comments: func(_ context.Context, _ int64, _ service.CommentQuery) (*service.CommentsResult, error) {
			return nil, service.ErrNotFound
		},
	}
	e := newCommentServer(svc)
	rec := postComment(t, e, "/api/entries/1/comments", `{}`)
	require.Equal(t, http.StatusNotFound, rec.Code)
}

func TestCommentHandler_根ID空回400(t *testing.T) {
	svc := &stubCommentService{
		replies: func(_ context.Context, _ int64, _ service.CommentReplyQuery) (*service.CommentsResult, error) {
			return nil, service.ErrInvalid
		},
	}
	e := newCommentServer(svc)
	rec := postComment(t, e, "/api/entries/1/comments/replies", `{"rootId":""}`)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}

func TestCommentHandler_未命中200空结果(t *testing.T) {
	svc := &stubCommentService{}
	e := newCommentServer(svc)
	rec := postComment(t, e, "/api/entries/1/comments", `{}`)
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), `"available":false`)
	require.Contains(t, rec.Body.String(), `"items":[]`)
}

func TestCommentHandler_FavoriteComments200(t *testing.T) {
	svc := &stubCommentService{
		favoriteComments: func(_ context.Context, id int64, req service.CommentQuery) (*service.CommentsResult, error) {
			require.Equal(t, int64(7), id)
			require.Equal(t, "hot", req.Sort)
			return &service.CommentsResult{Available: true, Items: []plugin.CommentItem{}, Sort: "hot"}, nil
		},
	}
	e := newCommentServer(svc)
	rec := postComment(t, e, "/api/entries/favorite%3A7/comments", `{"sort":"hot"}`)
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), `"available":true`)
}

func TestCommentHandler_FavoriteReplies200(t *testing.T) {
	svc := &stubCommentService{
		favoriteReplies: func(_ context.Context, id int64, req service.CommentReplyQuery) (*service.CommentsResult, error) {
			require.Equal(t, int64(7), id)
			require.Equal(t, "c1", req.RootID)
			return &service.CommentsResult{Available: true, Items: []plugin.CommentItem{}}, nil
		},
	}
	e := newCommentServer(svc)
	rec := postComment(t, e, "/api/entries/favorite%3A7/comments/replies", `{"rootId":"c1"}`)
	require.Equal(t, http.StatusOK, rec.Code)
	require.Contains(t, rec.Body.String(), `"available":true`)
}

func TestCommentHandler_Favorite非法ID400(t *testing.T) {
	svc := &stubCommentService{}
	e := newCommentServer(svc)
	rec := postComment(t, e, "/api/entries/favorite:abc/comments", `{}`)
	require.Equal(t, http.StatusBadRequest, rec.Code)
	rec = postComment(t, e, "/api/entries/favorite:0/comments/replies", `{"rootId":"c1"}`)
	require.Equal(t, http.StatusBadRequest, rec.Code)
}
