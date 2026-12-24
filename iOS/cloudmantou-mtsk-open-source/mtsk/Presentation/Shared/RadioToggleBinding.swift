//
//  RadioToggleBinding.swift
//  mtsk
//

import SwiftUI

extension Binding where Value == Bool {
    /// 单选式 Toggle 绑定：`isOn` 为当前是否选中，点选时执行 `action`（系统取消勾选被忽略）。
    static func radio(isOn: Bool, action: @escaping () -> Void) -> Binding<Bool> {
        Binding(get: { isOn }, set: { if $0 { action() } })
    }
}
