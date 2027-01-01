#!/usr/bin/env python3
"""续火花：网页代发后登录被作废，必须自动关掉续火花，不能按退避 / 回前台继续重发。

现象：登录成功 → 续火花网页代发 → 约 1 秒后私信接口全回 unexepcted session length →
会话被判作废、弹登录页；重新登录后续火花又按 retry 重发，登录再次被作废，看起来就是「不让登录」。
"""
import pathlib, re, unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent / "DouDuo"


class StreakStopAfterKick(unittest.TestCase):
    def setUp(self):
        self.src = (ROOT / "DYStreakKeeper.swift").read_text(encoding="utf-8")
        a = self.src.index("private func attempt(")
        self.attempt = self.src[a:self.src.index("private func sessionDroppedAfterSend(")]

    def test_probe_after_send_and_stop(self):
        send = self.attempt.index("DYChatWebSender.send(")
        after = self.attempt[send:]
        probe = after.index("await sessionDroppedAfterSend()")
        # 探测必须在判 delivered / backoff 之前
        self.assertLess(probe, after.index("if state == .delivered {"))
        self.assertIn("stopAfterKick(conv)", after[probe:probe + 120])

    def test_list_no_login_soon_after_submit_stops(self):
        head = self.attempt[:self.attempt.index("let byID")]
        self.assertRegex(head, r"DYIMError\.noLogin = error, let at = lastSubmittedAt")
        self.assertIn("stopAfterKick(conv)", head)

    def test_stop_disables_and_cancels_retry(self):
        body = self.src[self.src.index("private func stopAfterKick("):self.src.index("// MARK: - 幂等与退避")]
        self.assertIn("setEnabled(false)", body)
        self.assertIn("retryTask?.cancel()", body)
        self.assertIn("retryAt = nil", body)
        self.assertIn("reason=kicked", body)

    def test_probe_only_counts_explicit_no_login(self):
        body = self.src[self.src.index("private func sessionDroppedAfterSend("):self.src.index("private func stopAfterKick(")]
        self.assertIn("catch DYIMError.noLogin", body)
        self.assertRegex(body, r"\} catch \{\s*return false")

    def test_submit_marks_time_and_session_write(self):
        self.assertEqual(self.attempt.count("lastSubmittedAt = Date()"), 2)
        self.assertIn('noteWrite("streak")', self.attempt)


if __name__ == "__main__":
    unittest.main()
