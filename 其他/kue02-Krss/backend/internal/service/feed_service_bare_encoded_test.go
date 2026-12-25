package service_test

import (
	"context"
	"io"
	"net/http"
	"strings"
	"testing"

	"krss/backend/internal/repository/mock"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"
)

// Issue #3 回归：部分公众号 RSS 生成器会输出**裸 <encoded>**（缺 content: 命名空间，
// 标准写法应为 <content:encoded>）。gofeed v1.3.0 不消费这种裸标签，把 </encoded>
// 误当成 </item>，导致整份 feed 解析失败、添加订阅时报 "feed fetch failed"。
// gofeed v1.4.0+ 起改用 ForEachChild 逐元素 switch，能正确消费裸 <encoded>；
// 此用例守住解析行为，防止依赖回退到 v1.3.0。
const sampleRSSBareEncoded = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0">
<channel>
<title>Bare Encoded Feed</title>
<link>https://example.com</link>
<description>Desc</description>
<item>
  <title>Alpha</title>
  <link>https://example.com/a</link>
  <description>Summary A</description>
  <encoded><![CDATA[<p>Full body A</p>]]></encoded>
</item>
</channel>
</rss>`

func TestFeedService_Preview_BareEncodedElement(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	feedURL := "https://example.com/rss"
	client := &http.Client{
		Transport: roundTripperFunc(func(req *http.Request) (*http.Response, error) {
			return &http.Response{
				StatusCode: http.StatusOK,
				Body:       io.NopCloser(strings.NewReader(sampleRSSBareEncoded)),
				Header:     make(http.Header),
				Request:    req,
			}, nil
		}),
	}

	clientFactory := network.NewClientFactoryForTest(client)
	svc := service.NewFeedService(mock.NewMockFeedRepository(ctrl), mock.NewMockFolderRepository(ctrl), mock.NewMockEntryRepository(ctrl), nil, nil, clientFactory, nil, nil)

	preview, err := svc.Preview(context.Background(), feedURL)
	require.NoError(t, err, "裸 <encoded> 不应再让 feed 解析失败")
	require.Equal(t, "Bare Encoded Feed", preview.Title)
	require.NotNil(t, preview.ItemCount)
	require.Equal(t, 1, *preview.ItemCount)
}
