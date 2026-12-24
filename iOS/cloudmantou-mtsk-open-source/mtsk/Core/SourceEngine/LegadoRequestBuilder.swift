import Foundation

/// Stable request-builder façade retained for existing source runners.
/// AnalyzeURL semantics now live in `LegadoAnalyzeURLRuntime`; callers that
/// have not migrated do not need to know about the extraction.
struct LegadoRequestBuilder {
    private let runtime: LegadoAnalyzeURLRuntime

    init(
        javaScriptRuntime: JSRuntime,
        urlNormalizer: URLNormalizer,
        analyzer: LegadoRuleAnalyzer,
        cookieManager: CookieManager = .shared
    ) {
        // Keep the legacy initializer source-compatible; JS evaluation is
        // supplied through the injected evaluator below.
        _ = javaScriptRuntime
        runtime = LegadoAnalyzeURLRuntime(
            urlNormalizer: urlNormalizer,
            scriptEvaluator: LegadoScriptEvaluator(executionContext: .analyzeURL) { script, result, params in
                try analyzer.evaluateLegadoJS(
                    script: script,
                    result: result,
                    params: params,
                    executionContext: .analyzeURL
                )
            },
            headerScriptEvaluator: LegadoScriptEvaluator(executionContext: .analyzeURL) { script, result, params in
                try analyzer.evaluateLegadoJS(
                    script: script,
                    result: result,
                    params: params,
                    executionContext: .analyzeURL,
                    useSharedJSLibRealm: false
                )
            },
            cookieManager: cookieManager
        )
    }

    init(runtime: LegadoAnalyzeURLRuntime) {
        self.runtime = runtime
    }

    func build(
        ruleURL rawRuleURL: String?,
        context: LegadoActionContext,
        extraHeaders: [String: String] = [:],
        forcedWebJs: String? = nil,
        forcedSourceRegex: String? = nil,
        replaceSourceHeaders: Bool = false
    ) throws -> RequestDescriptor {
        try runtime.build(
            ruleURL: rawRuleURL,
            context: context,
            extraHeaders: extraHeaders,
            forcedWebJs: forcedWebJs,
            forcedSourceRegex: forcedSourceRegex,
            replaceSourceHeaders: replaceSourceHeaders
        )
    }

    func build(
        ruleURL rawRuleURL: String?,
        source: LegadoBookSource,
        baseURL: String,
        params: LegadoRuntimeParams,
        resultURL: String?,
        extraHeaders: [String: String] = [:],
        forcedWebJs: String? = nil,
        forcedSourceRegex: String? = nil,
        replaceSourceHeaders: Bool = false,
        debugStage: String? = nil
    ) throws -> RequestDescriptor {
        try runtime.build(
            ruleURL: rawRuleURL,
            source: source,
            baseURL: baseURL,
            params: params,
            resultURL: resultURL,
            extraHeaders: extraHeaders,
            forcedWebJs: forcedWebJs,
            forcedSourceRegex: forcedSourceRegex,
            replaceSourceHeaders: replaceSourceHeaders,
            debugStage: debugStage
        )
    }
}

/// AnalyzeURL-specific context that can be created from either the legacy JS
/// action context or the newer immutable stage context.
struct LegadoAnalyzeURLContext {
    let source: LegadoBookSource
    let baseURL: String
    let resultURL: String?
    let params: LegadoRuntimeParams
    let actionID: String?

    init(
        source: LegadoBookSource,
        baseURL: String,
        resultURL: String?,
        params: LegadoRuntimeParams,
        actionID: String?
    ) {
        self.source = source
        self.baseURL = baseURL
        self.resultURL = resultURL
        self.params = params
        self.actionID = actionID
    }

    init(action: LegadoActionContext) {
        source = action.source
        baseURL = action.baseURL
        resultURL = action.resultURL
        params = action.runtimeParams
        actionID = action.actionID
    }

    init(execution: SourceExecutionContext) {
        source = execution.source
        baseURL = execution.baseURL
        resultURL = execution.responseURL
        params = LegadoRuntimeParams(
            key: execution.key,
            page: execution.page,
            baseURL: execution.baseURL,
            redirectURL: execution.responseURL,
            book: execution.book,
            chapter: execution.chapter,
            filters: execution.filters,
            source: execution.source,
            extras: execution.extras
        )
        actionID = execution.actionID
    }
}

extension LegadoAnalyzeURLRuntime {
    func build(
        ruleURL rawRuleURL: String?,
        context: LegadoAnalyzeURLContext,
        extraHeaders: [String: String] = [:],
        forcedWebJs: String? = nil,
        forcedSourceRegex: String? = nil,
        replaceSourceHeaders: Bool = false,
        defaultMethod: HTTPMethod = .get
    ) throws -> RequestDescriptor {
        try build(
            ruleURL: rawRuleURL,
            source: context.source,
            baseURL: context.baseURL,
            params: context.params,
            resultURL: context.resultURL,
            extraHeaders: extraHeaders,
            forcedWebJs: forcedWebJs,
            forcedSourceRegex: forcedSourceRegex,
            replaceSourceHeaders: replaceSourceHeaders,
            debugStage: context.actionID,
            defaultMethod: defaultMethod
        )
    }
}
