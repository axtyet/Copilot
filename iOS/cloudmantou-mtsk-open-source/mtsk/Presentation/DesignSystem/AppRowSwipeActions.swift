import UIKit

/// UIKit 根据承载操作的行高决定胶囊外形。书源和书架使用同一套尺寸与操作顺序。
@MainActor
enum AppRowSwipeActions {
    static var rowHeight: CGFloat { AppSkinLayout.active.siteManager.isInk ? 50 : 44 }

    static func configuration(
        isPinned: Bool, middleTitle: String,
        onDelete: @escaping () -> Void, onMiddle: @escaping () -> Void, onPin: @escaping () -> Void
    ) -> UISwipeActionsConfiguration {
        func action(_ title: String, _ style: UIContextualAction.Style, _ color: UIColor,
                    _ perform: @escaping () -> Void) -> UIContextualAction {
            let action = UIContextualAction(style: style, title: title) { _, _, completion in
                perform()
                completion(true)
            }
            action.backgroundColor = color
            return action
        }

        let pinTitle = isPinned ? String(localized: "取消置顶") : String(localized: "置顶")
        let config = UISwipeActionsConfiguration(actions: [
            action(String(localized: "删除"), .destructive, AppRowActionColor.delete, onDelete),
            action(middleTitle, .normal, AppRowActionColor.share, onMiddle),
            action(pinTitle, .normal, AppRowActionColor.pin, onPin)
        ])
        config.performsFirstActionWithFullSwipe = false
        return config
    }
}
