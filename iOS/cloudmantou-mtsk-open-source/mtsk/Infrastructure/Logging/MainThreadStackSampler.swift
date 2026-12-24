import Foundation
import Darwin

/// 主线程卡住时抓它的调用栈，写进诊断日志，离线用这次构建的 dSYM 还原函数名。
///
/// 目标线程被挂起时可能正持有 malloc、dyld 或日志的锁，所以挂起期间只做不加锁的事：
/// `thread_get_state` 读寄存器，`vm_read_overwrite` 沿帧指针链读返回地址，写进预先分配的缓冲区。
/// 恢复线程之后才调 `dladdr`、拼字符串。只支持 arm64（真机与 Apple 芯片模拟器），其余平台返回空。
final class MainThreadStackSampler: @unchecked Sendable {
    struct Frame: Equatable {
        let address: UInt
        /// 镜像文件名（`mtsk`、`SwiftUI`、`WebKit`…）。
        let image: String
        /// 地址相对镜像加载基址的偏移；配合 dSYM 用 `atos -l` 还原。
        let offset: UInt
        /// 镜像导出的最近符号（Release 里本地符号已剥离，App 自己的函数大多要靠 dSYM）。
        let symbol: String?
    }

    private static let capacity = 64
    private var mainThread: thread_act_t?
    private let buffer = UnsafeMutablePointer<UInt>.allocate(capacity: capacity)

    /// 必须在主线程上调用一次，记下主线程的 Mach 端口。
    func registerCurrentThreadAsMain() {
        mainThread = mach_thread_self()
    }

    /// 挂起主线程取一次栈。只应从监测队列（单线程）调用。
    func sample() -> [Frame] {
        addresses().map(Self.describe)
    }

    private func addresses() -> [UInt] {
        guard let thread = mainThread else { return [] }
        var count = 0
        #if arch(arm64)
        guard thread_suspend(thread) == KERN_SUCCESS else { return [] }
        var state = arm_thread_state64_t()
        var stateCount = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &state) { pointer in
            pointer.withMemoryRebound(to: natural_t.self, capacity: Int(stateCount)) {
                thread_get_state(thread, thread_state_flavor_t(ARM_THREAD_STATE64), $0, &stateCount)
            }
        }
        if result == KERN_SUCCESS {
            buffer[count] = UInt(state.__pc)
            count += 1
            buffer[count] = UInt(state.__lr)
            count += 1
            var framePointer = UInt(state.__fp)
            // 帧记录：[上一帧的 fp, 返回地址]。读不到、不对齐、不往高地址走就停。
            while count < Self.capacity, framePointer != 0, framePointer & 0x7 == 0 {
                var record: (UInt, UInt) = (0, 0)
                var read: vm_size_t = 0
                let status = withUnsafeMutablePointer(to: &record) { pointer in
                    vm_read_overwrite(mach_task_self_, vm_address_t(framePointer),
                                      vm_size_t(MemoryLayout<(UInt, UInt)>.size),
                                      vm_address_t(UInt(bitPattern: pointer)), &read)
                }
                guard status == KERN_SUCCESS, record.1 != 0 else { break }
                buffer[count] = record.1
                count += 1
                guard record.0 > framePointer else { break }
                framePointer = record.0
            }
        }
        thread_resume(thread)
        #endif
        // 去掉指针认证位（arm64e 上返回地址带签名；arm64 上这一步什么都不改）。
        return (0..<count).map { buffer[$0] & 0x0000_000F_FFFF_FFFF }
    }

    private static func describe(_ address: UInt) -> Frame {
        var info = Dl_info()
        guard dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0, let base = info.dli_fbase else {
            return Frame(address: address, image: "?", offset: address, symbol: nil)
        }
        let image = info.dli_fname.map { URL(fileURLWithPath: String(cString: $0)).lastPathComponent } ?? "?"
        let symbol = info.dli_sname.map { String(cString: $0) }
        return Frame(address: address, image: image, offset: address - UInt(bitPattern: base), symbol: symbol)
    }

    /// 一帧一段：`镜像+0x偏移 符号`。符号太长会截断，偏移才是还原的依据。
    static func format(_ frame: Frame) -> String {
        let symbol = frame.symbol.map { " " + String($0.prefix(48)) } ?? ""
        return "\(frame.image)+0x\(String(frame.offset, radix: 16))\(symbol)"
    }
}
