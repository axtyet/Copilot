//
//  ReaderRecapSheet.swift
//  mtsk
//
//  端侧 AI 防剧透 PR6：手动触发的「前情回顾」结果弹层。只负责展示三态
//  （加载中/结果/失败），不碰 FoundationModels 或章节数据——那些都在
//  ReaderView.requestRecap() 里准备好，这里只管呈现。
//

import SwiftUI

struct ReaderRecapSheet: View {
    enum Presentation {
        case loading
        case result(String)
        case failed(String)
    }

    let bookTitle: String
    let presentation: Presentation
    let onDismiss: () -> Void

    var body: some View {
        CompatibleNavigationRoot {
            VStack(alignment: .leading, spacing: 16) {
                switch presentation {
                case .loading:
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在生成前情回顾…")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 40)
                case .result(let text):
                    ScrollView {
                        Text(text)
                            .appFont(size: 15)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                case .failed(let message):
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary)
                        Text(message)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 40)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, AppSpacing.standard)
            .padding(.top, 12)
            .navigationTitle("《\(bookTitle)》前情回顾")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: onDismiss)
                }
            }
        }
    }
}
