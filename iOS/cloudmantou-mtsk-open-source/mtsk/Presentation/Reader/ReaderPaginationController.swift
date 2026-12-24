import Foundation

enum ReaderPaginationController {
    static func progress(currentPage: Int, totalPages: Int) -> Double {
        guard totalPages > 1 else {
            return 0
        }
        return Double(currentPage) / Double(totalPages - 1)
    }

    static func pageIndex(forProgress value: Double, totalPages: Int) -> Int? {
        guard totalPages > 0 else {
            return nil
        }
        let target = Int((value * Double(totalPages - 1)).rounded())
        return min(max(target, 0), totalPages - 1)
    }
}
