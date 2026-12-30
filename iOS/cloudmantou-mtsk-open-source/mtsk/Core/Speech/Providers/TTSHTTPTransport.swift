//
//  TTSHTTPTransport.swift
//  mtsk
//

import Foundation

/// 原生厂商合成接口共用的单次 HTTP 发送与响应类型校验。
/// 只做一次发送和 `HTTPURLResponse` 校验：不重试、不预判 2xx、不映射状态码；
/// 请求构造、状态码分类与响应解析仍留在各厂商实现。
enum TTSHTTPTransport {
    /// 发送一次请求并返回原始数据与 HTTP 响应；底层网络错误按原路径抛出。
    static func send(
        _ request: URLRequest,
        using session: URLSession
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        return try validated(data: data, response: response)
    }

    /// 响应类型校验入口；单独暴露以便直接传入普通 `URLResponse` 验证非 HTTP 分支。
    static func validated(
        data: Data,
        response: URLResponse
    ) throws -> (data: Data, response: HTTPURLResponse) {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TTSServiceError.networkFailure("无效的 HTTP 响应")
        }
        return (data, httpResponse)
    }
}
