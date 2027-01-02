import SwiftUI

struct AboutScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @Environment(AppRouter.self) private var router
    @Environment(\.settingsDetailPush) private var settingsDetailPush

    @State private var updateState: UpdateState = .idle

    private enum UpdateState: Equatable {
        case idle
        case checking
        case latest
        case newer(String)
        case failed(String)

        var isChecking: Bool { self == .checking }
    }

    private var appIcon: UIImage? {
        UIImage(named: "AppIcon") ?? Bundle.main.iconImage
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    Group {
                        if let appIcon {
                            Image(uiImage: appIcon)
                                .resizable()
                                .scaledToFit()
                        } else {
                            Image(systemName: "play.rectangle.fill")
                                .resizable()
                                .scaledToFit()
                                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                        }
                    }
                    .frame(width: 84, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

                    Text(KazumiAppInfo.displayName)
                        .font(.title2.bold())
                    Text(String(localized: "版本 \(KazumiAppInfo.fullVersion)"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(String(localized: "规则 API 级别 \(KazumiAppInfo.ruleAPILevel)"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 12)

                actionRow(
                    title: "检测更新",
                    symbol: "arrow.triangle.2.circlepath",
                    detail: updateDetail,
                    isBusy: updateState.isChecking
                ) {
                    Task { await checkForUpdate() }
                }

                actionRow(
                    title: "查看更新日志",
                    symbol: "list.bullet.rectangle",
                    detail: "看每个版本改了什么"
                ) {
                    openChangelog()
                }

                VStack(spacing: 8) {
                    if let settingsDetailPush {
                        Button {
                            settingsDetailPush.push(SettingsDetailPage.deepLinks)
                        } label: {
                            licensesRow("深链")
                        }
                        .buttonStyle(.plain)
                    } else {
                        NavigationLink {
                            DeepLinksScreen()
                        } label: {
                            licensesRow("深链")
                        }
                        .buttonStyle(.plain)
                    }
                    linkRow(String(localized: "源码仓库"), url: KazumiAppInfo.sourceURL)
                    linkRow(String(localized: "问题反馈"), url: KazumiAppInfo.issuesURL)
                    linkRow(String(localized: "贡献指南"), url: KazumiAppInfo.contributingURL)
                    linkRow(String(localized: "Telegram 频道"), url: KazumiAppInfo.telegramURL)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("致谢 · 数据来源")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    linkRow(String(localized: "Bangumi 番组计划"), url: KazumiAppInfo.bangumiIndexURL)
                    linkRow("bangumi-data（CC BY 4.0）", url: KazumiAppInfo.bangumiDataIndexURL)
                    linkRow(String(localized: "bangumi-mal 映射表"), url: KazumiAppInfo.bangumiMALIndexURL)
                    linkRow("BangumiExtLinker（CC BY 4.0）", url: KazumiAppInfo.bangumiExtLinkerURL)
                    linkRow(String(localized: "AniSkip 片头片尾数据"), url: KazumiAppInfo.aniSkipIndexURL)
                    linkRow(String(localized: "AniList 放送时刻"), url: KazumiAppInfo.aniListIndexURL)
                    linkRow(String(localized: "弹弹play 弹幕"), url: KazumiAppInfo.dandanIndexURL)
                    linkRow(String(localized: "trace.moe 以图搜番"), url: KazumiAppInfo.traceMoeURL)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("致谢 · 开源项目")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    linkRow(String(localized: "mpv / MPVKit（播放内核）"), url: KazumiAppInfo.mpvKitURL)
                    linkRow(String(localized: "Anime4K（超分辨率着色器）"), url: KazumiAppInfo.anime4KURL)
                    linkRow(String(localized: "Fuzi（XPath 解析）"), url: KazumiAppInfo.fuziURL)
                    linkRow(String(localized: "GPL-3.0 许可证"), url: KazumiAppInfo.licenseURL)
                    if let settingsDetailPush {
                        Button {
                            settingsDetailPush.push(SettingsDetailPage.thirdPartyLicenses)
                        } label: {
                            licensesRow("第三方许可证")
                        }
                        .buttonStyle(.plain)
                    } else {
                        NavigationLink {
                            ThirdPartyLicensesScreen()
                        } label: {
                            licensesRow("第三方许可证")
                        }
                        .buttonStyle(.plain)
                    }
                }

                Text("本应用与上述数据提供方无隶属关系，番剧信息与评论版权归原作者所有。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                MadeWithAirBuild(.compact)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
        .settingsDetailNavigationTitle("关于", .inline)
    }

    private func openChangelog() {
        if let settingsDetailPush {
            settingsDetailPush.push(.changelog)
        } else {
            router.push(.changelog)
        }
    }

    private func actionRow(
        title: LocalizedStringKey,
        symbol: String,
        detail: LocalizedStringKey,
        isBusy: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    symbolIcon(symbol)
                    Text(title)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    detailView(detail, isBusy: isBusy, singleLine: true)
                }
                HStack(alignment: .top, spacing: 12) {
                    symbolIcon(symbol)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                        detailView(detail, isBusy: isBusy, singleLine: false)
                    }
                    Spacer(minLength: 0)
                    if !isBusy {
                        chevronIcon
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .background(
                KazumiPalette.cardShape(cornerRadius: 14, scheme: colorScheme, bordered: false)
            )
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }

    private func symbolIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(KazumiPalette.accent(for: colorScheme))
            .frame(width: 28)
            .fixedSize()
    }

    @ViewBuilder
    private func detailView(_ detail: LocalizedStringKey, isBusy: Bool, singleLine: Bool) -> some View {
        if isBusy {
            ProgressView().controlSize(.small)
        } else {
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(singleLine ? 1 : nil)
                .multilineTextAlignment(singleLine ? .trailing : .leading)
                .fixedSize(horizontal: !singleLine, vertical: true)
            if singleLine {
                chevronIcon
            }
        }
    }

    private var chevronIcon: some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
            .fixedSize()
    }

    private var updateDetail: LocalizedStringKey {
        switch updateState {
        case .idle: "检查是否有新版本"
        case .checking: "正在检查…"
        case .latest: "已是最新版本"
        case .newer(let version): "发现 \(version)"
        case .failed: "检查失败，可重试"
        }
    }

    // MARK: - 检测更新

    private func checkForUpdate() async {
        guard !updateState.isChecking else { return }
        updateState = .checking
        do {
            var request = URLRequest(url: KazumiAppInfo.latestReleaseAPIURL)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 15
            let (data, response) = try await KazumiNetworkPolicy.requestSession.session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                updateState = .failed(String(localized: "网络异常"))
                return
            }
            let json = try JSONValue.decode(data)
            let tag = json["tag_name"].stringValue ?? ""
            let remote = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            if remote.isEmpty {
                updateState = .failed(String(localized: "无法解析版本"))
                return
            }
            if VersionCompare.needUpdate(local: KazumiAppInfo.version, remote: remote) {
                updateState = .newer(remote)
                openURL(KazumiAppInfo.releasesURL)
            } else {
                updateState = .latest
            }
        } catch {
            updateState = .failed("检查失败，可重试")
        }
    }


    private func licensesRow(_ title: LocalizedStringKey) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .background(
            KazumiPalette.cardShape(cornerRadius: 14, scheme: colorScheme, bordered: false)
        )
    }

    private func linkRow(_ title: String, url: URL) -> some View {
        Button {
            openURL(url)
        } label: {
            HStack(spacing: 10) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.forward.app")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .background(
                KazumiPalette.cardShape(cornerRadius: 14, scheme: colorScheme, bordered: false)
            )
        }
        .buttonStyle(.plain)
    }
}

private extension Bundle {
    var iconImage: UIImage? {
        guard let icons = infoDictionary?["CFBundleIcons"] as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files = primary["CFBundleIconFiles"] as? [String],
              let last = files.last else { return nil }
        return UIImage(named: last)
    }
}

