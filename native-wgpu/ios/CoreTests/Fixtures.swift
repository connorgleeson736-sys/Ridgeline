import Foundation
import XCTest
#if canImport(RazorbackCore)
@testable import RazorbackCore
#elseif !CORE_IN_TESTS
@testable import Razorback
#endif

/// The Android app's test fixtures and assets (shared, not copied).
enum Fixtures {
    static var root: URL {
        // CoreTests/ -> native-wgpu/ios -> native-wgpu
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    static func fixture(_ name: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent("android/app/src/test/fixtures/\(name)"), encoding: .utf8)
    }
    static func fixtureData(_ name: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent("android/app/src/test/fixtures/\(name)"))
    }
    static var fixtures: URL { root.appendingPathComponent("android/app/src/test/fixtures") }
    /// Android's assets folder, as the app reads it.
    static let assets = FolderAssets(root.appendingPathComponent("android/app/src/main/assets"))
    static func asset(_ path: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent("android/app/src/main/assets/\(path)"))
    }
}
