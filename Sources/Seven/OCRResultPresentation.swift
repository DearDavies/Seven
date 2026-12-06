import Darwin

/// Let Vision's temporary graphics allocations become reclaimable before drawing the first text result.
enum OCRResultPresentation {
    private static let minimumTransientBytes = 32 * 1_024 * 1_024
    private static let remainingHeadroom = 8 * 1_024 * 1_024
    private static let maximumWait = Duration.milliseconds(1_150)
    private static let sampleInterval = Duration.milliseconds(40)

    static func waitForGraphics(from baseline: Int64) async throws {
        guard let current = graphicsFootprint(), current - baseline >= minimumTransientBytes else { return }
        let clock = ContinuousClock()
        let deadline = clock.now + maximumWait
        while let current = graphicsFootprint(), current - baseline > remainingHeadroom, clock.now < deadline {
            try await clock.sleep(until: min(deadline, clock.now + sampleInterval))
        }
    }

    static func graphicsFootprint() -> Int64? {
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(capacity)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS,
              let offset = MemoryLayout<task_vm_info_data_t>.offset(of: \.ledger_tag_graphics_footprint),
              Int(count) * MemoryLayout<integer_t>.stride >= offset + MemoryLayout<Int64>.size
        else { return nil }
        return info.ledger_tag_graphics_footprint
    }
}
