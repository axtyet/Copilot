import Foundation

/// The concrete Android object bound as `java` for one JavaScript evaluation.
/// This is a small dispatch key, not a second Java runtime or facade hierarchy.
enum LegadoJavaExecutionContext: String, CaseIterable, Sendable {
    case analyzeURL = "analyze-url"
    case analyzeRule = "analyze-rule"
    case baseSource = "base-source"
}
