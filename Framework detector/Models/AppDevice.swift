import Foundation

// MARK: - Device Hardware Info
struct AppDevice {
    /// True on Apple Silicon. Sparkle marks arm64-only updates with a
    /// hardware requirement, and those must never be installed on Intel Macs.
    static let isAppleSilicon: Bool = {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 else { return false }
        return value == 1
    }()

    static let currentSiliconIcon: String = {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let modelStr = String(cString: model)
        
        if modelStr.contains("Book") { return "laptopcomputer" }
        if modelStr.contains("mini") { return "macmini" }
        if modelStr.contains("Studio") { return "macstudio" }
        if modelStr.contains("iMac") { return "desktopcomputer" }
        if modelStr.contains("Pro") { return "macpro.gen3.fill" }
        
        // If it's a generic new identifier (like Mac14,2), fallback to apple logo
        return "applelogo"
    }()
}

// MARK: - Runtime
enum AppRuntime {
    /// True while the app is hosting an XCTest bundle. Launch-time work such
    /// as the initial scan and Sparkle's updater stays out of the way then,
    /// so unit tests start against a quiet app.
    static let isTesting: Bool = {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
    }()
}
