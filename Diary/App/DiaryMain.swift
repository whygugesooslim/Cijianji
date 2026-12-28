import SwiftUI

// Choose the host before SwiftUI constructs the app, its delegates or library.
@main
struct DiaryMain {
    @MainActor static func main() {
        #if DEBUG
        if launch == .unitTests {
            UnitTestHost.main()
            return
        }
        #endif
        DiaryApp.main()
    }

    #if DEBUG
    enum Launch: Equatable {
        case application, unitTests
        #if targetEnvironment(simulator)
        case interface(UUID)
        #endif
    }

    static let launch = destination(arguments: ProcessInfo.processInfo.arguments,
                                    environment: ProcessInfo.processInfo.environment,
                                    xctestLoaded: NSClassFromString("XCTestCase") != nil)

    static func destination(arguments: [String], environment: [String: String], xctestLoaded: Bool) -> Launch {
        if environment["XCTestBundlePath"]?.hasSuffix(".xctest") == true ||
            environment["XCTestConfigurationFilePath"]?.hasSuffix(".xctestconfiguration") == true {
            return .unitTests
        }
        #if targetEnvironment(simulator)
        if arguments.contains("-DiaryUI") {
            guard let i = arguments.firstIndex(of: "-DiaryLibrary"), i + 1 < arguments.count,
                  let id = UUID(uuidString: arguments[i + 1]) else { return .unitTests }
            return .interface(id)
        }
        #endif
        return xctestLoaded ? .unitTests : .application
    }
    #endif
}

#if DEBUG
private struct UnitTestHost: App {
    var body: some Scene {
        WindowGroup {
            ZStack {
                #if os(iOS)
                LaunchSurface()
                #endif
                Text("正在运行单元测试")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .background(.background.opacity(0.88), in: Capsule())
            }
        }
    }
}
#endif
