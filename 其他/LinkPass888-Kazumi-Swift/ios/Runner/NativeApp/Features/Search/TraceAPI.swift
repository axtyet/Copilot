import Foundation

private struct TraceResponseError: Decodable {
    let error: String?
}

enum TraceAPI {
    enum SearchFailure: Error, Equatable {
        case unreadableLink
        case ambiguousImage
        case imageTooLarge
        case rateLimited
        case service
    }

    private static let searchEndpoint = "https://api.trace.moe/search"
    private static let sessionProvider = ProxyAwareURLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        configuration.waitsForConnectivity = false
        KazumiNetworkPolicy.applyProxy(to: configuration)
        return configuration
    }

    static func searchByImageData(_ data: Data, anilistInfo: Int = 2) async throws -> [TraceResultItem] {
        var request = try makeRequest(anilistInfo: anilistInfo, imageURL: nil)
        request.httpBody = data
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        return try await send(request, isLink: false)
    }

    static func searchByImageURL(_ imageURL: URL, anilistInfo: Int = 2) async throws -> [TraceResultItem] {
        let request = try makeRequest(anilistInfo: anilistInfo, imageURL: imageURL)
        return try await send(request, isLink: true)
    }

    static func makeRequest(anilistInfo: Int, imageURL: URL?) throws -> URLRequest {
        guard var components = URLComponents(string: searchEndpoint) else { throw SearchFailure.service }
        var query = [URLQueryItem(name: "anilistInfo", value: String(anilistInfo))]
        if let imageURL {
            query.append(URLQueryItem(name: "url", value: imageURL.absoluteString))
        }
        components.queryItems = query
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw SearchFailure.service }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue(HTTPHeaders.randomUserAgent(), forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func send(_ request: URLRequest, isLink: Bool) async throws -> [TraceResultItem] {
        let data: Data
        let status: Int
        do {
            let (body, response) = try await sessionProvider.session.data(for: request)
            let limit = 2 * 1024 * 1024
            guard let http = response as? HTTPURLResponse, response.expectedContentLength <= Int64(limit) else {
                throw SearchFailure.service
            }
            guard body.count <= limit else { throw SearchFailure.service }
            data = body
            status = http.statusCode
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SearchFailure.service
        }
        return try decodeResponse(data, status: status, isLink: isLink)
    }

    static func decodeResponse(_ data: Data, status: Int, isLink: Bool) throws -> [TraceResultItem] {
        let responseError = try? JSONDecoder().decode(TraceResponseError.self, from: data)
        let message = responseError?.error?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if isLink {
            if message.hasPrefix("failed to fetch image") {
                if status == 413 || message.contains(": response body exceeds maximum allowed size of ")
                    || (message.contains(": response size (") && message.hasSuffix("limit of 26214400 bytes")) {
                    throw SearchFailure.imageTooLarge
                }
                throw SearchFailure.unreadableLink
            }
            if message.hasPrefix("invalid image url") { throw SearchFailure.unreadableLink }
        }
        if status == 413 { throw SearchFailure.imageTooLarge }
        if status == 402 || status == 429 || message.hasPrefix("search quota depleted")
            || message == "concurrency limit exceeded" {
            throw SearchFailure.rateLimited
        }
        if isLink {
            if message == "failed to process image" || message == "failed to process file"
                || [400, 415, 422].contains(status) {
                throw SearchFailure.ambiguousImage
            }
        }
        guard (200..<300).contains(status), message.isEmpty else { throw SearchFailure.service }
        if status == 204 { return [] }
        guard let json = try? JSONValue.decode(data), json.objectValue != nil else {
            throw SearchFailure.service
        }
        let item = ImageSearchItem.fromJSON(json)
        if let results = item.result { return results }
        if json["result"].isNull, item.frameCount != nil || responseError?.error != nil { return [] }
        throw SearchFailure.service
    }
}
