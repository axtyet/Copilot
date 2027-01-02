package service

import "testing"

func TestIsErrorOrEmptyContent(t *testing.T) {
	if !IsErrorOrEmptyContent("正常标题", "") {
		t.Fatal("空正文应跳过")
	}
	if !IsErrorOrEmptyContent("正常标题", "<p> </p><script>x</script>") {
		t.Fatal("去标签后为空应跳过")
	}
	if !IsErrorOrEmptyContent("404 Not Found", "<p>页面走丢了</p>") {
		t.Fatal("错误页标题 + 短正文应跳过")
	}
	if !IsErrorOrEmptyContent("正常标题", "<p>请完成验证码后继续访问</p>") {
		t.Fatal("短正文含验证码标记应跳过")
	}
	if !IsErrorOrEmptyContent("正常标题", "<p>Please enable JavaScript to continue.</p>") {
		t.Fatal("短正文含 JS 拦截标记应跳过")
	}
	// 正常长文里讨论 404 / 验证码不应误伤。
	longBody := "<p>本文详细讨论了 HTTP 404、验证码和页面不存在等错误页的设计历史与排查方法。</p>"
	for i := 0; i < 8; i++ {
		longBody += "<p>这是一段正常正文，包含足够多的文字来通过长度判断，避免被误判成错误页。</p>"
	}
	if IsErrorOrEmptyContent("HTTP 404 排查", longBody) {
		t.Fatal("正常长文不应被误判为错误页")
	}
	if IsErrorOrEmptyContent("正常标题", "<p>这是一段正常的短内容，只有几十个字，但没有错误标记。</p>") {
		t.Fatal("正常短正文不应被误判为错误页")
	}
}
