import Foundation
import JavaScriptCore
import XCTest
@testable import mtsk

final class JSContextExceptionHandlingTests: XCTestCase {
    private func assertJavaScriptFailure(
        _ expression: () throws -> Any,
        file: StaticString = #filePath,
        line: UInt = #line,
        validate: (String) -> Void
    ) {
        do {
            _ = try expression()
            XCTFail("Expected ReaderError.javaScriptExecutionFailed", file: file, line: line)
        } catch ReaderError.javaScriptExecutionFailed(let message) {
            validate(message)
        } catch {
            XCTFail("Unexpected error: \(error)", file: file, line: line)
        }
    }

    func testJSRuntimeHandlesUnstringifiableExceptionsWithoutRecursion() {
        let runtime = JSRuntime(environment: .current, cryptoBridge: CryptoBridge())
        let config: [String: Any] = ["bookSourceUrl": "https://exception-test.example"]

        // 1. 异常对象的 toString() 再次抛出自身：不得在 exceptionHandler 内无限递归爆栈
        assertJavaScriptFailure({
            try runtime.evaluateSync(
                script: "var bad = { toString: function() { throw bad; } }; throw bad;",
                config: config,
                params: [:],
                result: nil
            )
        }) { message in
            XCTAssertEqual(message, "未知异常")
        }

        // 2. Object.create(null) 与 Symbol 均无法被 JSValueToStringCopy 正常字符串化
        assertJavaScriptFailure({
            try runtime.evaluateSync(
                script: "throw Object.create(null);",
                config: config,
                params: [:],
                result: nil
            )
        }) { message in
            XCTAssertEqual(message, "未知异常")
        }

        assertJavaScriptFailure({
            try runtime.evaluateSync(
                script: "throw Symbol('cf-challenge');",
                config: config,
                params: [:],
                result: nil
            )
        }) { message in
            XCTAssertEqual(message, "未知异常")
        }

        // 3. Error.prototype.toString 被破坏为持续抛错时，仍能经 C API 读取 name/message 恢复可读错误
        assertJavaScriptFailure({
            try runtime.evaluateSync(
                script: """
                Error.prototype.toString = function() { throw new Error('toString-loop'); };
                throw new TypeError('broken-prototype');
                """,
                config: config,
                params: [:],
                result: nil
            )
        }) { message in
            XCTAssertEqual(message, "TypeError: broken-prototype")
        }
    }

    func testJSRuntimeHandlesDeepRecursionStackOverflowOnBackgroundThread() async {
        let runtime = JSRuntime(environment: .current, cryptoBridge: CryptoBridge())
        let config: [String: Any] = ["bookSourceUrl": "https://stack-overflow-test.example"]

        let message: String? = await Task.detached(priority: .userInitiated) {
            do {
                _ = try runtime.evaluateSync(
                    script: "function recurse(n) { return recurse(n + 1) + 1; } recurse(0);",
                    config: config,
                    params: [:],
                    result: nil
                )
                return nil
            } catch ReaderError.javaScriptExecutionFailed(let text) {
                return text
            } catch {
                return "unexpected:\(error)"
            }
        }.value

        XCTAssertNotNil(message)
        XCTAssertTrue(
            message?.localizedCaseInsensitiveContains("stack") == true,
            "Expected stack overflow message after unwinding JSC frames, got: \(message ?? "nil")"
        )
    }

    func testJSRuntimeNestedJSLibReentryRestoresEnclosingExceptionHandler() {
        let runtime = JSRuntime(environment: .current, cryptoBridge: CryptoBridge())
        let config: [String: Any] = [
            "bookSourceUrl": "https://reentry-exception-test.example",
            "jsLib": "var sharedHelper = function() { return 'ok'; };"
        ]
        var innerErrorMessage: String?

        let hooks = JSRuntimeEvaluationHooks(
            sourceLogin: {
                do {
                    _ = try runtime.evaluateSync(
                        script: "var loop = { toString: function() { throw loop; } }; throw loop;",
                        config: config,
                        params: [:],
                        result: nil
                    )
                } catch ReaderError.javaScriptExecutionFailed(let message) {
                    innerErrorMessage = message
                    throw ReaderError.javaScriptExecutionFailed(message)
                }
            }
        )

        assertJavaScriptFailure({
            try runtime.evaluateSync(
                script: """
                var loginErr = _nativeSourceLogin();
                throw new Error('outer:' + loginErr);
                """,
                config: config,
                params: [:],
                result: nil,
                hooks: hooks
            )
        }) { message in
            XCTAssertEqual(innerErrorMessage, "未知异常")
            XCTAssertEqual(message, "Error: outer:未知异常")
        }
    }

    func testResetExceptionHandlerRestoresNonNilDefaultHandlerAndDiscardsDirtyPooledContext() throws {
        let context = try XCTUnwrap(JSContext())
        JSContextExceptionSupport.resetExceptionHandler(on: context)
        context.evaluateScript("throw new Error('reset-check');")
        XCTAssertNotNil(context.exception)
        XCTAssertEqual(
            JSContextExceptionSupport.formatException(context.exception, in: context, fallback: "fallback"),
            "Error: reset-check"
        )

        // 破坏全局清理阶段所需方法时，releaseReusableContext 必须安全捕获异常并丢弃脏上下文，不得空回调崩溃
        let runtime = JSRuntime(environment: .current, cryptoBridge: CryptoBridge())
        let config: [String: Any] = ["bookSourceUrl": "https://cleanup-throw-test.example"]
        let result = try runtime.evaluateSync(
            script: """
            Object.getOwnPropertyNames = function() { throw new Error('cleanup-boom'); };
            return 'done';
            """,
            config: config,
            params: [:],
            result: nil
        ) as? String
        XCTAssertEqual(result, "done")
        XCTAssertEqual(runtime.reusableContextPoolCount, 0)
    }

    func testXBSJSSessionHandlesUnstringifiableExceptionsAndPreservesNonASCIIRetry() throws {
        let runner = XBSJavaScriptCoreRunner(engine: XBSJSEngine())

        // 1. toString() 抛错的异常对象不引发无限递归
        do {
            _ = try runner.call(
                script: XBSJSFunction.source(for: "var e = { toString: function() { throw e; } }; throw e;"),
                arguments: [[:], [:]],
                legacyFunction: nil
            )
            XCTFail("Expected XBSJavaScriptError")
        } catch let error as XBSJavaScriptError {
            XCTAssertEqual(error.message, "未知脚本错误")
        }

        // 2. Error.prototype.toString 被破坏时仍能经 C API 读取 name/message
        do {
            _ = try runner.call(
                script: XBSJSFunction.source(for: """
                Error.prototype.toString = function() { throw new Error('loop'); };
                throw new RangeError('xbs-broken');
                """),
                arguments: [[:], [:]],
                legacyFunction: nil
            )
            XCTFail("Expected XBSJavaScriptError")
        } catch let error as XBSJavaScriptError {
            XCTAssertEqual(error.message, "RangeError: xbs-broken")
        }

        // 3. 保留香色未加引号中文常量自动重试语义
        let encoded = try runner.call(
            script: XBSJSFunction.source(for: "return encodeURIComponent(小说);"),
            arguments: [[:], [:]],
            legacyFunction: nil
        ) as? String
        XCTAssertEqual(encoded, "%E5%B0%8F%E8%AF%B4")
    }
}
