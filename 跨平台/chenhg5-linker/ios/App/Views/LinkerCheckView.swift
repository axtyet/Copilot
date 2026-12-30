import SwiftUI

/// "Is Linker slowing me down?" (Settings): one button, about ten seconds,
/// then the answer in a sentence with the numbers under it (LinkerCheck).
struct LinkerCheckView: View {
    @EnvironmentObject private var model: AppModel
    @State private var result: LinkerCheck?
    @State private var running: Bool
    @State private var problem = ""

    /// Screenshots start with a result, or while it runs.
    init(result: LinkerCheck? = nil, running: Bool = false) {
        _result = State(initialValue: result)
        _running = State(initialValue: running)
    }

    var body: some View {
        Form {
            if let result, !running {
                Section {
                    answer(result)
                }
                .panelRows()
                Section {
                    ForEach(result.rows(bytes: formatBytes), id: \.title) { row($0) }
                }
                .panelRows()
            }

            Section {
                if running {
                    HStack(spacing: Space.m) {
                        ProgressView()
                        Text(Words.ui("net.checking")).foregroundStyle(Palette.muted)
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    Button(Words.ui(result == nil ? "phone.check.start" : "net.again"), action: check)
                }
            } footer: {
                if !problem.isEmpty {
                    Text(problem).foregroundStyle(Palette.warn)
                } else {
                    Text(Words.ui("phone.check.hint"))
                }
            }
            .panelRows()

            Section {
                ShareLink(Words.ui("phone.report"), item: ProblemReport(), preview: SharePreview(Words.ui("phone.report")))
            } footer: {
                Text(Words.ui("phone.check.report") + "\n\n" + Words.ui("phone.report.hint"))
            }
            .panelRows()
        }
        .linkerList()
        .contentMargins(.bottom, tabBarClearance, for: .scrollContent)
        .navigationTitle(Words.ui("phone.check"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func answer(_ r: LinkerCheck) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(r.words.says).font(.lkHeadline).foregroundStyle(Palette.fg)
            if let next = r.words.next {
                Text(next).font(.lkBody).foregroundStyle(Palette.muted)
            }
            if r.verdict == "line" {
                // Lines has the speed test too.
                Button(Words.ui("home.switchLine")) { model.tab = .lines }
                    .buttonStyle(SecondaryButtonStyle())
                    .padding(.top, Space.xs)
            }
        }
        .padding(.vertical, Space.xs)
    }

    private func row(_ r: LinkerCheck.Row) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent {
                Text(verbatim: r.value).font(.lkNumber(.callout)).foregroundStyle(Palette.fg)
            } label: {
                Text(Words.ui(r.title)).foregroundStyle(Palette.fg)
            }
            if let name = r.name {
                Text(verbatim: name).font(.lkCaption).foregroundStyle(Palette.muted)
            }
            if let detail = r.detail {
                Text(verbatim: detail).font(.lkCaption).foregroundStyle(Palette.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func check() {
        running = true
        problem = ""
        Task {
            do {
                result = try await Task.detached {
                    try LinkerClient.shared().post("/v1/diagnostics/speedcheck", Empty(), as: LinkerCheck.self)
                }.value
            } catch {
                result = nil
                problem = error.localizedDescription
            }
            running = false
        }
    }
}
