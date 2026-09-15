import Foundation
import os

/// 常驻轻量诊断：内存 footprint 周期上报 + 主线程心跳看门狗。
///
/// 目的不是监控用户，而是给"用久了变卡"类问题留现场线索：
/// 配合 HistoryViewModel 里"查询 >50ms 记日志"，再卡的时候看日志就能区分
/// 是查询慢（数据库侧）、主线程被堵（渲染/IO 侧）还是内存压力（footprint 持续上涨）。
enum RuntimeDiagnostics {

    static func start() {
        startFootprintLogging()
        startMainThreadWatchdog()
    }

    // MARK: - 内存 footprint

    /// 进程物理内存占用（字节），失败返回 nil
    private static func footprint() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return info.phys_footprint
    }

    /// 每 30 分钟记一条内存占用；长期运行后回看趋势即可判断有没有泄漏型增长
    private static func startFootprintLogging() {
        DispatchQueue.global(qos: .utility).async {
            while true {
                Thread.sleep(forTimeInterval: 1800)
                guard let bytes = footprint() else { continue }
                let mb = String(format: "%.1f", Double(bytes) / 1048576)
                AppLog.app.info("内存占用 \(mb) MB")
            }
        }
    }

    // MARK: - 主线程心跳

    /// 后台线程每 5 秒向主队列派发一个空任务并计时：主线程被堵住时，
    /// 任务实际执行会明显晚于入队时间，超过阈值记一条日志
    private static func startMainThreadWatchdog() {
        DispatchQueue.global(qos: .utility).async {
            while true {
                Thread.sleep(forTimeInterval: 5)
                let enqueued = DispatchTime.now()
                DispatchQueue.main.async {
                    let deltaMs = Double(DispatchTime.now().uptimeNanoseconds - enqueued.uptimeNanoseconds) / 1_000_000
                    if deltaMs > 500 {
                        let delta = String(format: "%.0f", deltaMs)
                        AppLog.app.error("主线程响应延迟 \(delta) ms（看门狗心跳点）")
                    }
                }
            }
        }
    }
}
