import Foundation

/// Compatibility seam for the existing LegadoSourceActionRunner. The runner
/// still owns the source-specific orchestration, but all new code can consume
/// the same immutable context and response boundary without importing the
/// runner's private helpers.
enum LegacySourcePipelineAdapter {
    static func executionContext(
        sourceID: String,
        source: LegadoBookSource,
        actionID: String,
        key: String?,
        page: Int,
        baseURL: String?,
        responseURL: String?,
        book: [String: String],
        chapter: [String: String],
        filters: [String: String],
        extras: [String: Any]
    ) -> SourceExecutionContext {
        SourceExecutionContext(
            sourceID: sourceID,
            source: source,
            actionID: actionID,
            key: key,
            page: page,
            baseURL: baseURL,
            responseURL: responseURL,
            book: book,
            chapter: chapter,
            filters: filters,
            extras: extras.reduce(into: [String: String]()) { result, pair in
                let value = String(describing: pair.value).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    result[pair.key] = value
                }
            }
        )
    }

    static func responseContext(
        request: RequestDescriptor,
        response: LoadedResponse
    ) -> SourceResponseContext {
        SourceResponseContext(
            requestURL: request.url,
            baseURL: request.url,
            response: response
        )
    }
}
