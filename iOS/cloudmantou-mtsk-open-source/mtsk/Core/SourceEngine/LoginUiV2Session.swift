import Combine
import Foundation

struct LoginUiV2Render {
    let rows: [RowUi]
    let storedValues: [String: String]
}

struct LoginUiV2Field: Identifiable {
    let id: String
    let row: RowUi

    init(_ row: RowUi) {
        self.row = row
        if row.isInput, let key = row.key {
            id = "field:\(key)"
        } else if let action = row.action {
            id = "action:\(action)"
        } else {
            // Labels may repeat; their identity is retained until the next successful render.
            id = "label:\(UUID().uuidString)"
        }
    }
}

/// V2 owns its state and field keys. V1's name-keyed form and login() are never involved.
@MainActor
final class LoginUiV2Session: ObservableObject {
    @Published private(set) var fields: [LoginUiV2Field] = []
    @Published private(set) var values: [String: String] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var stateJson = "{}"
    @Published private(set) var message: String?
    @Published private(set) var isBusy = false
    @Published private(set) var isClosed = false
    @Published private(set) var countdownDeadlines: [String: Date] = [:]

    private let render: (String) async throws -> LoginUiV2Render
    private let action: (String, String, String) async throws -> LoginUiV2.ActionResult
    private let save: (String) -> Bool
    private let clear: () async -> Void
    private let isCurrent: () -> Bool
    private let now: () -> Date
    private var sessionValues: [String: String] = [:]
    private var activeOperation: UUID?
    private var isActive = true
    private var didStart = false

    init(
        render: @escaping (String) async throws -> LoginUiV2Render,
        action: @escaping (String, String, String) async throws -> LoginUiV2.ActionResult,
        save: @escaping (String) -> Bool,
        clear: @escaping () async -> Void = {},
        isCurrent: @escaping () -> Bool = { true },
        now: @escaping () -> Date = Date.init
    ) {
        self.render = render
        self.action = action
        self.save = save
        self.clear = clear
        self.isCurrent = isCurrent
        self.now = now
    }

    convenience init(source: LegadoBookSource, service: LegadoAccessActionService, isCurrent: @escaping () -> Bool) {
        self.init(
            render: { try await service.loadLoginUiV2(for: source, stateJson: $0) },
            action: { try await service.runLoginActionV2(for: source, action: $0, stateJson: $1, formJson: $2) },
            save: { service.saveLoginInfoV2($0, for: source) },
            clear: { _ = await service.signOut(source: source) },
            isCurrent: isCurrent
        )
    }

    func start() async {
        guard !didStart else { return }
        didStart = true
        await refresh()
    }

    func refresh() async {
        guard let operation = beginOperation() else { return }
        defer { endOperation(operation) }
        do {
            try await renderState(stateJson, errors: errors, operation: operation)
        } catch {
            report(error, operation: operation)
        }
    }

    func setValue(_ value: String, for key: String) {
        guard isActive, isCurrent(), !isBusy, fields.contains(where: { $0.row.isInput && $0.row.key == key }) else { return }
        values[key] = value
        sessionValues[key] = value
        errors.removeValue(forKey: key)
    }

    func secondsRemaining(for action: String, at date: Date) -> Int {
        guard let deadline = countdownDeadlines[action] else { return 0 }
        return max(0, Int(exactly: ceil(deadline.timeIntervalSince(date))) ?? Int.max)
    }

    func dispatch(_ actionName: String) async {
        guard let row = fields.first(where: {
            [RowUi.RowType.button, RowUi.RowType.toggle].contains($0.row.type) && $0.row.action == actionName
        })?.row,
              secondsRemaining(for: actionName, at: now()) == 0,
              let operation = beginOperation() else { return }
        defer { endOperation(operation) }
        errors = [:]
        do {
            let formJson = try LoginUiV2Evaluator.jsonLiteral(values)
            let command = try await action(actionName, stateJson, formJson)
            guard accepts(operation) else { return }
            guard !command.malformed else {
                message = "登录动作返回了无效命令"
                return
            }
            // Persistence is ordered before close/state, and only after the transaction check.
            if let login = command.loginJson, !save(login) {
                message = "登录资料保存失败，请重试"
                return
            }
            if command.close {
                isClosed = true
                isActive = false
                return
            }
            let fieldErrors = command.error ?? [:]
            if fieldErrors.isEmpty, let seconds = row.countdown, seconds > 0 {
                countdownDeadlines[actionName] = now().addingTimeInterval(TimeInterval(seconds))
            }
            if let candidate = command.stateJson {
                // A failed render keeps the old state, rows and typed values together.
                do {
                    try await renderState(candidate, errors: fieldErrors, operation: operation)
                } catch {
                    if accepts(operation) { applyErrors(fieldErrors) }
                    throw error
                }
            } else {
                applyErrors(fieldErrors)
            }
        } catch {
            report(error, operation: operation)
        }
    }

    func signOut() async {
        guard let operation = beginOperation() else { return }
        defer { endOperation(operation) }
        await clear()
        guard accepts(operation) else { return }
        sessionValues = [:]
        values = [:]
        errors = [:]
        countdownDeadlines = [:]
        // Old steps may carry account data. Do not retain them after explicit sign-out.
        stateJson = "{}"
        fields = []
        do {
            try await renderState("{}", errors: [:], operation: operation)
            if accepts(operation) { message = "已清除登录状态" }
        } catch {
            report(error, operation: operation)
        }
    }

    func invalidate() {
        isActive = false
        activeOperation = nil
        isBusy = false
        countdownDeadlines = [:]
    }

    private func renderState(_ candidate: String, errors: [String: String], operation: UUID) async throws {
        let result = try await render(candidate)
        guard accepts(operation) else { return }
        var next: [String: String] = [:]
        for row in result.rows where row.isInput {
            guard let key = row.key else { continue }
            let resolved = LoginUiV2.resolveFieldValue(
                renderValue: row.value, sessionInput: sessionValues[key], stored: result.storedValues[key]
            )
            switch row.type {
            case RowUi.RowType.select:
                let options = row.options ?? []
                next[key] = resolved.flatMap { options.contains($0) ? $0 : nil } ?? options.first ?? ""
            case RowUi.RowType.toggle:
                next[key] = resolved == "true" ? "true" : "false"
            default:
                next[key] = resolved ?? ""
            }
        }
        stateJson = candidate
        fields = result.rows.map(LoginUiV2Field.init)
        values = next
        sessionValues.merge(next) { _, rendered in rendered }
        applyErrors(errors)
    }

    private func applyErrors(_ fieldErrors: [String: String]) {
        errors = fieldErrors
        let keys = Set(fields.compactMap { $0.row.isInput ? $0.row.key : nil })
        let general = fieldErrors.keys.sorted().filter { !keys.contains($0) }.compactMap { fieldErrors[$0] }
        message = general.isEmpty ? nil : general.joined(separator: "\n")
    }

    private func beginOperation() -> UUID? {
        guard isActive, isCurrent(), !isBusy, !isClosed else { return nil }
        let operation = UUID()
        activeOperation = operation
        isBusy = true
        message = nil
        return operation
    }

    private func accepts(_ operation: UUID) -> Bool {
        isActive && isCurrent() && !Task.isCancelled && activeOperation == operation
    }

    private func endOperation(_ operation: UUID) {
        guard activeOperation == operation else { return }
        activeOperation = nil
        isBusy = false
    }

    private func report(_ error: Error, operation: UUID) {
        guard accepts(operation), !(error is CancellationError) else { return }
        message = "登录操作失败：\(error.localizedDescription)"
    }
}
