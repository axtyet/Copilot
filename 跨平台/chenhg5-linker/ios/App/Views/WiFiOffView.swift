import SwiftUI

/// The Wi-Fi networks where Linker is off (Settings; WiFiOff.swift): iOS
/// turns it off there and on again elsewhere, also with the app closed.
struct WiFiOffView: View {
    @State private var names = WiFiOff.names
    @State private var name = ""
    @State private var problem = ""
    /// Linker is on, and iOS keeps it off for now.
    @State private var waiting: Bool
    /// The last save: the next one waits for it.
    @State private var saving: Task<Void, Never>?
    /// Screenshots: waiting is as given, not asked of iOS.
    private let fixture: Bool

    init(waiting: Bool = false) {
        _waiting = State(initialValue: waiting)
        fixture = waiting
    }

    var body: some View {
        Form {
            if waiting {
                Section {
                    Text(Words.ui("phone.wifiOff.waiting")).foregroundStyle(Palette.fg)
                    Button(Words.ui("phone.wifiOff.stayOff")) {
                        Task {
                            do {
                                try await Task.detached { try VPNController().stopVPN() }.value
                                waiting = false
                            } catch {
                                fail(error)
                            }
                        }
                    }
                }
                .panelRows()
            }
            Section {
                ForEach(names, id: \.self) { n in
                    Text(verbatim: n)
                        .foregroundStyle(Palette.fg)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                save(names.filter { $0 != n })
                            } label: {
                                Label(Words.ui("phone.remove"), systemImage: "trash")
                            }
                        }
                }
                HStack {
                    TextField(Words.ui("phone.wifiOff.name"), text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(add)
                    Button(Words.ui("phone.wifiOff.add"), action: add)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } footer: {
                VStack(alignment: .leading, spacing: Space.s) {
                    if !problem.isEmpty {
                        Text(problem).foregroundStyle(Palette.warn)
                    }
                    Text(Words.ui("phone.wifiOff.hint"))
                }
            }
            .panelRows()
        }
        .linkerList()
        .contentMargins(.bottom, tabBarClearance, for: .scrollContent)
        .navigationTitle(Words.ui("phone.wifiOff"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // Leaving or joining a network while the page is open.
            while !fixture, !Task.isCancelled {
                waiting = await OnDemand.waiting()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func add() {
        switch WiFiOff.adding(name, to: names) {
        case .success(let list):
            name = ""
            save(list)
        case .failure(.empty):
            break
        case .failure(.tooLong):
            problem = Words.ui("phone.wifiOff.tooLong")
        case .failure(.listed):
            problem = Words.ui("phone.wifiOff.listed")
        }
    }

    private func save(_ list: [String]) {
        problem = ""
        names = list
        WiFiOff.names = list
        let last = saving
        saving = Task {
            await last?.value
            do {
                try await OnDemand.settingsChanged()
            } catch {
                fail(error)
            }
        }
    }

    private func fail(_ error: Error) {
        problem = Words.ui("phone.wifiOff.error", ["err": error.localizedDescription])
    }
}
