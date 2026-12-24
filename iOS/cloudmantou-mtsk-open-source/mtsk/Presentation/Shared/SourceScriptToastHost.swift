//
//  SourceScriptToastHost.swift
//  mtsk
//
//  书源脚本提示的呈现宿主。根视图和登录弹窗各挂一个；只有最上层宿主渲染，
//  所以弹窗打开时提示显示在弹窗里，关闭后回到根视图。
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

extension View {
    func sourceScriptToastHost(_ center: SourceScriptToastCenter?) -> some View {
        modifier(SourceScriptToastHostModifier(center: center))
    }
}

private struct SourceScriptToastHostModifier: ViewModifier {
    let center: SourceScriptToastCenter?

    func body(content: Content) -> some View {
        if let center {
            content.overlay(SourceScriptToastOverlay(center: center))
        } else {
            content
        }
    }
}

private struct SourceScriptToastOverlay: View {
    @ObservedObject var center: SourceScriptToastCenter
    @State private var hostID: UUID?

    private var visibleToast: SourceScriptToastCenter.Toast? {
        guard let hostID, center.activeHostID == hostID else { return nil }
        return center.current
    }

    var body: some View {
        VStack {
            Spacer()
            if let toast = visibleToast {
                AppToastBanner(message: toast.message, lineLimit: 6)
                    .padding(.bottom, 28)
                    .id(toast.id)
                    .appAnnounces(toast.message)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .animation(AppMotion.standard, value: visibleToast?.id)
        .onAppear {
            if hostID == nil {
                hostID = center.registerHost()
            }
        }
        .onDisappear {
            if let hostID {
                center.unregisterHost(hostID)
            }
            hostID = nil
        }
        // 跟随提示本身而不是可见性变化播报，宿主切换时不重复朗读。
        .onChangeCompat(of: center.current?.id) { _ in
            announce(visibleToast?.message)
        }
    }

    private func announce(_ message: String?) {
        #if canImport(UIKit)
        guard let message else { return }
        UIAccessibility.post(notification: .announcement, argument: message)
        #endif
    }
}
