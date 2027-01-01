#!/usr/bin/env python3
"""原生发私信必须关：imapi 发送会被风控 KICK 并作废登录。
转发：面板里直接显示网页朋友行，由用户亲手点按发送；发文字走网页输入框。"""
from pathlib import Path
root = Path(__file__).resolve().parent.parent / "DouDuo"
sw = (root / "DYNativeSwitchScreen.swift").read_text()
im = (root / "DYNativeIM.swift").read_text()
msg = (root / "DouyinMessages.swift").read_text()
checks = [
    ("发文字开关固定关", ".imText: false" in sw),
    ("转发开关固定关，不再脚本代发", "case .forward, .imText: false" in sw and "default: true" in sw),
    ("转发开关关时用网页朋友行", "private var webPicker: Bool { onlineActionsAllowed && !DYForwardWebModel.nativeCard" in msg),
    ("发送总闸关", "static let directSendAllowed = false" in im),
    ("sendContent 先过总闸", "guard Self.directSendAllowed else {" in im),
    ("转发直发要过总闸", "if Self.nativeCard, DYNativeIM.directSendAllowed, !layoutFixture, let item, let conv = nativeConversationIDs[contact.id] {" in msg),
    ("网页兜底走官方 confirmSharee", "await window.__ddNativeForward.send(expected, recipient, note)" in msg),
    ("网页列表里找不到人时提示", "网页分享列表里没有这位朋友" in msg),
    ("点发送立刻关面板后台发", "if model.sendInBackground(to: selected, item: item, note: shareNote) {" in msg),
    ("关面板不取消后台发", "guard sending, !dispatched, !sendingInBackground else { return }" in msg),
    ("没预热时现建网页", 'DYLiveModel.log("DDFORWARD send web-create")' in msg),
    ("发完弹轻提示", 'DYActionHUD.show("已发送给 \\(name)", icon: "paperplane.fill", duration: 2.5)' in msg),
]
feed = (root / "DouyinFeedView.swift").read_text()
checks += [
    ("刷视频不预加载分享网页", "cachedNative.preload" not in feed and "func preload(" not in msg),
    ("闲置后释放分享网页", 'DYLiveModel.log("DDFORWARD web-release idle")' in msg and "model.scheduleIdleRelease()" in msg),
]
streak = (root / "DYStreakKeeper.swift").read_text()
sender = (root / "DYChatWebSender.swift").read_text()
live = (root / "DouyinLiveChat.swift").read_text()
checks += [
    ("续火花不再直发", "sendTextReceipt" not in streak and "DYChatWebSender.send(body, conversationID: c.id)" in streak),
    ("续火花未确认不补发", "reason=unconfirmed-stop" in streak),
    ("后台代发走官方输入框", "DYChatComposerBridge.edit(web" in sender and "action: .send" in sender),
    ("直播点赞走官网双击", "await likeViaWeb(count: count, targetRoom: targetRoom, token: token)" in live and "#LikeLayout > div" in live),
]
cm = (root / "DYChatComposerModel.swift").read_text()
checks += [
    ("进聊天输入框立刻可用", "func attachNative(id: String) {\n        guard id.hasPrefix(\"conversation:\") else { return }" in cm),
    ("发文字排队后台走网页输入框", "sendQueued()" in cm and "DYChatComposerBridge.act(web, id: id, action: .send" in cm),
    ("网页连不上改开后台网页代发", "composer.detachedSend = Self.detachedChatSend" in msg and "DYChatWebSender.send(text, conversationID: convID)" in msg),
    ("排队发送不直发 imapi", "sendTextReceipt" not in cm.split("private func sendQueued()")[1].split("func perform(")[0]),
]
bad = [n for n, ok in checks if not ok]
assert not bad, "失败: " + ", ".join(bad)
print("✅ 原生发私信已关（转发用网页朋友行亲手点发送；发文字走网页输入框）")
