import SwiftUI

struct OnboardingView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedPage = 0

    let isReplay: Bool
    private let pages = OnboardingPage.pages

    init(isReplay: Bool = false) {
        self.isReplay = isReplay
    }

    var body: some View {
        VStack(spacing: 0) {
            if isReplay {
                HStack {
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭")
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }

            TabView(selection: $selectedPage) {
                ForEach(Array(pages.enumerated()), id: \.offset) { index, page in
                    OnboardingPageView(page: page)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            VStack(spacing: 22) {
                HStack(spacing: 8) {
                    ForEach(pages.indices, id: \.self) { index in
                        Capsule()
                            .fill(index == selectedPage ? Color.wlocAccent : Color.secondary.opacity(0.25))
                            .frame(width: index == selectedPage ? 24 : 8, height: 8)
                            .animation(
                                reduceMotion ? nil : .spring(response: 0.3),
                                value: selectedPage
                            )
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("第 \(selectedPage + 1) 页，共 \(pages.count) 页")

                Button {
                    advance()
                } label: {
                    Text(buttonTitle)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.wlocAccent)
                .foregroundStyle(.wlocOnAccent)
                .controlSize(.large)
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
    }

    private var isLastPage: Bool {
        selectedPage == pages.count - 1
    }

    private func advance() {
        if isLastPage {
            if isReplay {
                dismiss()
            } else {
                appModel.completeOnboarding()
            }
        } else if reduceMotion {
            selectedPage += 1
        } else {
            withAnimation {
                selectedPage += 1
            }
        }
    }

    private var buttonTitle: String {
        if !isLastPage { return "继续" }
        return isReplay ? "完成" : "开始"
    }
}

private struct OnboardingPageView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let page: OnboardingPage

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 28) {
                    Spacer(minLength: 20)

                    Image(systemName: page.symbol)
                        .font(.system(
                            size: dynamicTypeSize.isAccessibilitySize ? 44 : 58,
                            weight: .semibold
                        ))
                        .foregroundStyle(page.tint)
                        .frame(
                            width: dynamicTypeSize.isAccessibilitySize ? 96 : 128,
                            height: dynamicTypeSize.isAccessibilitySize ? 96 : 128
                        )
                        .background(
                            page.tint.opacity(0.12),
                            in: RoundedRectangle(
                                cornerRadius: dynamicTypeSize.isAccessibilitySize ? 26 : 32,
                                style: .continuous
                            )
                        )
                        .accessibilityHidden(true)

                    VStack(spacing: 12) {
                        Text(page.title)
                            .font(.largeTitle.bold())
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)

                        if !page.message.isEmpty {
                            Text(page.message)
                                .font(.title3)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .lineSpacing(4)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 28)

                    if page.showsUsageStatisticsControl {
                        usageStatisticsCard
                            .padding(.horizontal, 24)
                    }

                    Spacer(minLength: 20)
                }
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var usageStatisticsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(
                "使用统计",
                isOn: Binding(
                    get: { appModel.sharesAnonymousUsageStatistics },
                    set: appModel.setSharesAnonymousUsageStatistics
                )
            )
            .font(.headline)

            Text("只发送匿名的功能使用次数。\n随时可在设置里关闭。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

private struct OnboardingPage {
    let symbol: String
    let title: String
    let message: String
    let tint: Color
    let showsUsageStatisticsControl: Bool

    init(
        symbol: String,
        title: String,
        message: String,
        tint: Color,
        showsUsageStatisticsControl: Bool = false
    ) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.tint = tint
        self.showsUsageStatisticsControl = showsUsageStatisticsControl
    }

    static var pages: [OnboardingPage] {
        [
            OnboardingPage(
                symbol: "mappin.and.ellipse",
                title: "选个位置",
                message: "在地图上点一下，把这台 iPhone 定到那里。",
                tint: .wlocAccentDeep
            ),
            OnboardingPage(
                symbol: "magnifyingglass",
                title: "搜索或收藏",
                message: "搜地名或直接点地图，常去的地方存下来随时用。",
                tint: .wlocAccentDeep
            ),
            OnboardingPage(
                symbol: "checkmark.shield.fill",
                title: "开始之前",
                message: "首次使用会让你添加一个 VPN 配置，点允许即可。",
                tint: .teal
            ),
            OnboardingPage(
                symbol: "chart.bar.fill",
                title: "使用统计",
                message: "",
                tint: .purple,
                showsUsageStatisticsControl: true
            )
        ]
    }
}

#Preview {
    OnboardingView()
        .environment(AppModel())
}
