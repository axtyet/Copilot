//
//  ImageSearchController.swift
//  Kazumi
//
//  预览只跟随当前草稿；识别状态只由提交或显式清除改变。
//

import Foundation
import ImageIO
import Observation

@MainActor
@Observable
final class ImageSearchController {
    enum Status: Equatable {
        case noMatches
        case invalidLink
        case unreadableLink
        case unreadablePhoto
        case imageTooLarge
        case rateLimited
        case failed
    }

    enum Outcome {
        case idle
        case searching
        case matches([TraceResultItem])
        case status(Status)
    }

    private(set) var outcome: Outcome = .idle
    var isSearching: Bool { if case .searching = outcome { true } else { false } }

    private(set) var previewURL: URL?
    private(set) var previewImage: CGImage?
    @ObservationIgnored private var previewRevision = 0
    @ObservationIgnored private var previewCheck: ImageSearchLinkProbe.Result?
    @ObservationIgnored private var previewTask: Task<ImageSearchLinkProbe.Result?, Never>?
    @ObservationIgnored private var generation = 0

    private let searchData: @Sendable (Data) async throws -> [TraceResultItem]
    private let searchLink: @Sendable (URL) async throws -> [TraceResultItem]
    private let inspectLink: @Sendable (URL, ImageSearchLinkProbe.Result?) async -> ImageSearchLinkProbe.Result

    init(
        searchData: @escaping @Sendable (Data) async throws -> [TraceResultItem] = { try await TraceAPI.searchByImageData($0) },
        searchLink: @escaping @Sendable (URL) async throws -> [TraceResultItem] = { try await TraceAPI.searchByImageURL($0) },
        inspectLink: @escaping @Sendable (URL, ImageSearchLinkProbe.Result?) async -> ImageSearchLinkProbe.Result = ImageSearchLinkProbe.read(_:previous:)
    ) {
        self.searchData = searchData
        self.searchLink = searchLink
        self.inspectLink = inspectLink
    }

    func clear() {
        generation += 1
        outcome = .idle
    }

    /// 提交时发现输入不可用，也是一条完整的识别结果。
    func rejectInput(_ status: Status) {
        guard !isSearching else { return }
        generation += 1
        outcome = .status(status)
    }

    /// 只更新草稿的预览，不清除、不作废已提交的识别结果。
    func updatePreview(for url: URL?) {
        guard url != previewURL else { return }
        previewTask?.cancel()
        previewTask = nil
        previewRevision += 1
        previewURL = url
        setPreview(nil)
        guard let url else { return }
        let revision = previewRevision
        previewTask = Task { [weak self, inspectLink] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return nil }
            let check = await inspectLink(url, nil)
            guard let self, !Task.isCancelled, self.previewRevision == revision else { return nil }
            self.setPreview(check)
            self.previewTask = nil
            return check
        }
    }

    func search(imageData: Data) async {
        guard !isSearching else { return }
        let current = beginSearch()
        do {
            let matches = try await searchData(imageData)
            finish(matchOutcome(matches), generation: current)
        } catch {
            finish(failureOutcome(error), generation: current)
        }
    }

    func search(imageURL: URL) async {
        guard !isSearching else { return }
        let current = beginSearch()
        let revision = previewRevision
        let previous = imageURL == previewURL ? previewCheck : nil
        let pending = imageURL == previewURL ? previewTask : nil

        let fallback: Status
        do {
            let matches = try await searchLink(imageURL)
            guard matches.isEmpty else {
                finish(matchOutcome(matches), generation: current)
                return
            }
            fallback = .noMatches
        } catch TraceAPI.SearchFailure.ambiguousImage {
            fallback = .failed
        } catch {
            finish(failureOutcome(error), generation: current)
            return
        }

        // 正常命中或有明确错误时不查源站。需要辨别时，复用同一草稿尚在进行的读取；
        // 提交前已完成的预览只提供 HTTP 验证器，不能拿旧图片替代这次请求的结果。
        guard current == generation, !Task.isCancelled else {
            finish(.idle, generation: current)
            return
        }
        let check: ImageSearchLinkProbe.Result
        if let fresh = await pending?.value {
            check = fresh
        } else {
            guard current == generation, !Task.isCancelled else {
                finish(.idle, generation: current)
                return
            }
            check = await inspectLink(imageURL, previous)
            if current == generation, !Task.isCancelled, revision == previewRevision, imageURL == previewURL {
                if case .unavailable = check {
                    // 暂时连不上不影响已经显示的预览，也不拿它当作这次的证据。
                } else {
                    setPreview(check)
                }
            }
        }
        let status: Status = switch check {
        case .unreadable: .unreadableLink
        case .tooLarge: .imageTooLarge
        case .image, .unavailable: fallback
        }
        finish(.status(status), generation: current)
    }

    private func setPreview(_ check: ImageSearchLinkProbe.Result?) {
        previewCheck = check
        previewImage = check?.image
    }

    private func beginSearch() -> Int {
        generation += 1
        outcome = .searching
        return generation
    }

    private func finish(_ newOutcome: Outcome, generation current: Int) {
        guard current == generation else { return }
        outcome = Task.isCancelled ? .idle : newOutcome
    }

    private func matchOutcome(_ matches: [TraceResultItem]) -> Outcome {
        guard !matches.isEmpty else { return .status(.noMatches) }
        return .matches(matches.sorted { ($0.similarity ?? 0) > ($1.similarity ?? 0) })
    }

    private func failureOutcome(_ error: any Error) -> Outcome {
        if error is CancellationError { return .idle }
        return switch error as? TraceAPI.SearchFailure {
        case .unreadableLink: .status(.unreadableLink)
        case .imageTooLarge: .status(.imageTooLarge)
        case .rateLimited: .status(.rateLimited)
        default: .status(.failed)
        }
    }
}
