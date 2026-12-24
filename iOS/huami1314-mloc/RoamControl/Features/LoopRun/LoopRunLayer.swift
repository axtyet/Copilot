import MapKit
import SwiftUI

/// 环线预览要联动的两件事：规划出新路线时把镜头框过去；面板开着时，
/// 在地图上点选（或搜索选中）的新位置就是新起点。
///
/// 收在一个修饰符里：`HomeView` 的主体已经很长，少挂几个 `onChange` 能少给编译器添负担。
/// 显式标 `@MainActor`：里面要同步读写主线程隔离的 `LoopRunPlanner` 与 `MapViewModel`。
@MainActor
private struct LoopRunLayer: ViewModifier {
    let planner: LoopRunPlanner
    let mapModel: MapViewModel

    func body(content: Content) -> some View {
        content
            .onChange(of: planner.candidate?.id) { _, newID in
                guard newID != nil, planner.isActive, let candidate = planner.candidate else { return }
                mapModel.frame(candidate.points)
            }
            // 盯整个选中点而不只是它的 id：点地图选点时先是坐标文字、反查完才换成地名，
            // id 不变。同一个点只换了名字时，卡片上的起点名跟着换，但不重新规划。
            .onChange(of: mapModel.selectedLocation) { _, target in
                guard planner.isActive, let target else { return }
                if target.id == planner.start?.id {
                    planner.refreshStart(target)
                } else {
                    planner.setStart(target)
                }
            }
    }
}

extension View {
    /// 挂上跑步环线的联动：新路线出来时取景，面板开着时跟着选中的位置换起点。
    func loopRunLayer(planner: LoopRunPlanner, mapModel: MapViewModel) -> some View {
        modifier(LoopRunLayer(planner: planner, mapModel: mapModel))
    }
}
