import Foundation

struct SelectionMenuModel {
    struct Option {
        var title: String
        var isSelected: Bool
        var action: () -> Void
    }

    var options: [Option]
}
