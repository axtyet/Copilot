import Foundation

extension String {
    /// 把连续空白（含换行）折叠成一个空格，用于只有一行高度的标签。
    ///
    /// 书源经常把多个值用换行拼在一起交给同一个字段：
    /// 作者 `天蚕土豆\n《斗破苍穹》漫画创作组\n依漫`、最新章节 `149话\n2013-09-17 07:45`。
    /// 单行标签渲染这种值时，要么折成好几行把整行挤乱，要么在第一个换行处被省略号截断，
    /// 后半截（常常是日期）就永远看不到了。折叠后两种情况都不会发生，而原始值不动。
    var collapsedToSingleLine: String {
        components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// `collapsedToSingleLine` 之后为空就当没有值。
    var nonEmptySingleLine: String? {
        let collapsed = collapsedToSingleLine
        return collapsed.isEmpty ? nil : collapsed
    }
}
