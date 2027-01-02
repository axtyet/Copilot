//
//  ThirdPartyLicensesScreen.swift
//  Kazumi
//
//  对应原版「第三方许可证」页（Flutter 的 LicensePage + 注册进
//  LicenseRegistry 的条目，见 lib/services/network/bangumi_data_licenses.dart）。
//
//  此页直接展示仓库 licenses/ 下随包一起打进 App 的许可文本：
//  bangumi-data 的署名等。
//  文件在 project.yml 里以 folder reference 打进 bundle，运行时按目录枚举。
//

import SwiftUI

struct LicenseDocument: Identifiable, Hashable {
    let id: String
    let group: String
    let title: String
    let text: String?

    static func loadAll(bundle: Bundle = .main) -> [LicenseDocument] {
        guard let root = bundle.url(forResource: "licenses", withExtension: nil) else {
            return []
        }
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var documents: [LicenseDocument] = []
        for case let url as URL in enumerator {
            let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile ?? false
            guard isFile else { continue }
            let relative = url.path.replacingOccurrences(of: root.path, with: "")
            let parts = relative.split(separator: "/").map(String.init)
            guard url.pathExtension.lowercased() != "pem" else { continue }
            let group = parts.count > 1 ? parts[0] : ""
            let name = parts.last ?? url.lastPathComponent
            let text = (try? String(contentsOf: url, encoding: .utf8))
                ?? (try? String(contentsOf: url, encoding: .isoLatin1))
            documents.append(
                LicenseDocument(
                    id: relative,
                    group: group,
                    title: name,
                    text: text
                )
            )
        }
        return documents.sorted {
            ($0.group, $0.title) < ($1.group, $1.title)
        }
    }
}

struct ThirdPartyLicensesScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.settingsDetailPush) private var settingsDetailPush

    private let documents: [LicenseDocument]

    init(documents: [LicenseDocument] = LicenseDocument.loadAll()) {
        self.documents = documents
    }

    private var groups: [(title: String, documents: [LicenseDocument])] {
        let titled = Dictionary(grouping: documents, by: \.group)
        let names: [String: String] = [
            "bangumi-data": String(localized: "bangumi-data 数据署名"),
            "": "其他"
        ]
        return titled
            .map { (names[$0.key] ?? $0.key, $0.value) }
            .sorted { $0.0 < $1.0 }
    }

    var body: some View {
        List {
            if documents.isEmpty {
                Section {
                    Group {
                        Text("这个版本里没有打包许可文本。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
                }
            }
            ForEach(groups, id: \.title) { group in
                Section(group.title) {
                    Group {
                        ForEach(group.documents) { document in
                            if let settingsDetailPush {
                                Button {
                                    settingsDetailPush.push(SettingsDetailPage.licenseText(document))
                                } label: {
                                    HStack(spacing: 8) {
                                        documentLabel(document)
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                            } else {
                                NavigationLink {
                                    LicenseTextScreen(document: document)
                                } label: {
                                    documentLabel(document)
                                }
                            }
                        }
                    }
                    .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
                }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
        .settingsDetailNavigationTitle("第三方许可证", .inline)
    }

    @ViewBuilder
    private func documentLabel(_ document: LicenseDocument) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(document.title)
                .font(.subheadline)
                .foregroundStyle(.primary)
            if document.text == nil {
                Text("文件读不出来")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct LicenseTextScreen: View {
    let document: LicenseDocument
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            Text(document.text ?? String(localized: "这个文件在当前包里读不出来。"))
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(KazumiPalette.groupedRow(for: colorScheme))
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
        .settingsDetailNavigationTitle(LocalizedStringKey(document.title), .inline)
    }
}
