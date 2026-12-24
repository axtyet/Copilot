import Combine
import Foundation

/// 当前阅读位置能否用于“从当前位置听”：正文已加载且有内容才算就绪（对齐在线阅读器的起播前检查）。
enum LocalSpeechLocationReadiness {
    case ready
    /// 正文已加载但为空：在线阅读器静默不起播。
    case empty
    /// 正文尚未加载完成：提示稍后重试。
    case notReady
}

@MainActor
final class LocalBookSpeechController: ObservableObject {
    @Published var needsConfiguration = false
    /// 起播过程中的轻提示（与在线阅读器一致走 toast，不弹窗）。
    @Published var noticeMessage: String?
    @Published var positionChoice: ReadAloudPositionChoice?
    @Published private(set) var isStarting = false
    private var startTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private let activeProfile: @MainActor () -> TTSProviderProfile
    private var activeConsentGate: ReaderCloudConsentGate?

    init(activeProfile: @escaping @MainActor () -> TTSProviderProfile = { TTSProfileStore.shared.activeProfile }) {
        self.activeProfile = activeProfile
    }

    func start(book: LocalBook, currentChapter: Int, pdfPageCount: Int,
               transform: ReadAloudTextTransform,
               repository: any ReadAloudProgressRepositoryProtocol,
               fromCurrentChapter: Bool = false, currentTextOffset: Int = 0,
               currentPageLength: Int = 1, checkPositionConflict: Bool = true,
               consentGate: ReaderCloudConsentGate,
               currentLocationReadiness: LocalSpeechLocationReadiness = .ready,
               onBeginFollowing: (@MainActor () -> Void)? = nil) {
        cancelPendingStart()
        activeConsentGate = consentGate
        noticeMessage = nil
        let profile = activeProfile()
        guard consentGate.requireConsent(for: profile, retry: { [weak self] in
            self?.start(book: book, currentChapter: currentChapter, pdfPageCount: pdfPageCount,
                transform: transform, repository: repository, fromCurrentChapter: fromCurrentChapter,
                currentTextOffset: currentTextOffset, currentPageLength: currentPageLength,
                checkPositionConflict: checkPositionConflict, consentGate: consentGate,
                currentLocationReadiness: currentLocationReadiness, onBeginFollowing: onBeginFollowing)
        }) else { return }
        let ticket = generation
        isStarting = true
        startTask = Task { [weak self] in
            guard let self else { return }
            defer { if ticket == self.generation { self.isStarting = false } }
            do {
                let session = ReadAloudSessionStore.shared
                var plan: ReadAloudStartPlan
                if fromCurrentChapter {
                    plan = ReadAloudStartPlan(decision: .fromCurrentLocation, resume: nil)
                } else {
                    do {
                        plan = try await ReadAloudStartResolver.plan(currentBookID: LocalBookReadAloudSource.bookID(for: book),
                                                                      session: session, repository: repository)
                    } catch is CancellationError {
                        return
                    } catch {
                        // 与在线阅读器一致：读库失败只提示重试，绝不降级为从当前位置开始。
                        guard ticket == self.generation else { return }
                        self.noticeMessage = "读取听书进度失败，请重试"
                        return
                    }
                }
                try Task.checkCancellation()
                guard ticket == self.generation else { return }
                let candidateResume = plan.resume ?? (plan.decision == .resumePaused ? session.currentResumeProgress : nil)
                if checkPositionConflict, let resume = candidateResume {
                    let needsChoice = ReadAloudReadingPosition.needsChoice(listeningChapter: resume.chapterIndex,
                        listeningOffset: resume.textOffset, readingChapter: currentChapter,
                        readingOffset: currentTextOffset, pageLength: currentPageLength)
                    switch ReadAloudPositionChoiceResolver.outcome(
                        plan: plan, candidateResume: resume, needsChoice: needsChoice,
                        preference: ReadAloudPositionPreference.current) {
                    case .ask:
                        self.positionChoice = ReadAloudPositionChoice(resume: resume,
                            listenTitle: resume.chapterTitle,
                            readingTitle: book.chapters.indices.contains(currentChapter)
                                ? book.chapters[currentChapter].title : "第 \(currentChapter + 1) 页",
                            resumesPausedSession: plan.decision == .resumePaused)
                        return
                    case .startFromCurrent:
                        plan = ReadAloudStartPlan(decision: .fromCurrentLocation, resume: nil)
                    case .proceedStored:
                        break
                    }
                }
                if plan.decision == .none || plan.decision == .resumePaused {
                    // 原地恢复暂停/同书已在播：不动跟随状态，与在线一致。
                    if plan.decision == .resumePaused { session.resume() }
                } else {
                    onBeginFollowing?()
                    guard self.activeProfile().isCredentialConfigurationComplete else {
                        self.needsConfiguration = true
                        return
                    }
                    let source = LocalBookReadAloudSource.make(book: book, pdfPageCount: pdfPageCount, transform: transform)
                    let resume = plan.resume.flatMap { source.resolveResumeDescriptor(for: $0) }
                    if resume == nil {
                        // 从当前位置起播（含继续进度定位失败的回退）：与在线阅读器一致，先确认正文/位置就绪。
                        switch currentLocationReadiness {
                        case .ready:
                            break
                        case .empty:
                            return
                        case .notReady:
                            self.noticeMessage = "阅读位置尚未就绪，请稍后重试"
                            return
                        }
                    }
                    guard let target = resume ?? source.chapters.first(where: { $0.index == currentChapter }) ?? source.chapters.first else {
                        throw LocalBookImportError.invalid("本书暂无可朗读的章节，请等待书籍加载完成。")
                    }
                    session.startFromSource(context: source.context, source: source,
                                            startChapterIndex: target.index, initialTitle: target.title,
                                            startUTF16Offset: resume == nil ? currentTextOffset : plan.resume?.textOffset,
                                            resumeAnchor: resume == nil ? nil : plan.resume?.anchorText,
                                            resumeAnchorPrefix: resume == nil ? nil : plan.resume?.anchorPrefix,
                                            resumeChapterLength: resume == nil ? nil : plan.resume?.chapterLength)
                }
            } catch is CancellationError {
                // Closing the reader invalidates pending startup, not established playback.
            } catch let error as LocalBookImportError {
                guard ticket == self.generation else { return }
                self.noticeMessage = error.localizedDescription
            } catch {
                guard ticket == self.generation else { return }
                self.noticeMessage = "启动听书失败：\(error.localizedDescription)"
            }
        }
    }

    func cancelPendingStart() {
        activeConsentGate?.cancelPending()
        positionChoice = nil
        generation &+= 1
        startTask?.cancel()
        startTask = nil
        isStarting = false
    }
}
