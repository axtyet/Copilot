//
//  CacheDirectoryBackupExclusion.swift
//  mtsk
//
//  可重新下载的缓存放在 Application Support 时（避免被系统随时清掉），
//  必须标记为不进 iCloud/电脑备份（iOS 数据存储规范，审核 2.23）。
//  标记在目录上即覆盖其下全部文件；重复设置无副作用，启动时补标旧目录。
//

import Foundation

enum CacheDirectoryBackupExclusion {
    /// 创建目录（如不存在）并标记为不备份。失败只影响备份体积，不抛出。
    static func prepare(_ directory: URL, fileManager: FileManager = .default) {
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    static func isExcluded(_ directory: URL) -> Bool {
        (try? directory.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true
    }
}
