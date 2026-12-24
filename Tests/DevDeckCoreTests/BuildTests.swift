import XCTest
@testable import DevDeckCore

final class BuildTests: XCTestCase {
    private var root = ""
    override func setUp() { root = NSTemporaryDirectory() + "devdeck-build-" + UUID().uuidString }
    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private func put(_ path: String, _ text: String) throws {
        let p = root + "/" + path
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: p, atomically: true, encoding: .utf8)
    }
    private func gradleConfig(_ name: String, _ task: String, _ extra: String = "") -> String {
        """
        <component name="ProjectRunConfigurationManager"><configuration default="false" name="\(name)" type="GradleRunConfiguration" \(extra)>
        <ExternalSystemSettings><option name="scriptParameters" value="--max-workers=2" />
        <option name="taskNames"><list><option value="\(task)" /></list></option></ExternalSystemSettings></configuration></component>
        """
    }
    private func scheme(_ config: String, app: String?) -> String {
        "<Scheme><LaunchAction buildConfiguration=\"\(config)\">"
            + (app.map { "<BuildableProductRunnable><BuildableReference BuildableName=\"\($0)\"/></BuildableProductRunnable>" } ?? "")
            + "</LaunchAction></Scheme>"
    }

    func testMultiplatformProjectListsEveryVariant() throws {
        try put("gradlew", "")
        try put(".run/a.run.xml", gradleConfig("android-DEV-PayOFF", ":android:app:runDevPayOffDebug"))
        try put(".run/b.run.xml", gradleConfig("android-PROD", ":android:app:installProdDebug"))
        try put(".run/c.run.xml", gradleConfig("검사", ":verifyArchitecture"))
        try put(".idea/workspace.xml", gradleConfig("임시", ":android:app:installX", "temporary=\"true\""))
        let schemes = "iosApp/iosApp.xcodeproj/xcshareddata/xcschemes/"
        try put(schemes + "ios-DEV-PayOFF.xcscheme", scheme("DebugPayOff", app: "Shop.app"))
        try put(schemes + "Library.xcscheme", scheme("Debug", app: nil))
        try put("iosApp/iosApp.xcodeproj/xcuserdata/me.xcuserdatad/xcschemes/iosApp.xcscheme", scheme("Debug", app: "Shop.app"))
        try put("iosApp/Packages/iosApp.xcodeproj/xcshareddata/xcschemes/copy.xcscheme", scheme("Debug", app: "Shop.app"))
        let c = Projects.configs(in: root)
        XCTAssertEqual(c.map(\.name), ["android-DEV-PayOFF", "android-PROD", "ios-DEV-PayOFF", "iosApp"])
        XCTAssertEqual(c[0].kind, .gradle(tasks: [":android:app:runDevPayOffDebug"], args: ["--max-workers=2"]))
        XCTAssertEqual(c[2].kind, .xcode(container: root + "/iosApp/iosApp.xcodeproj", scheme: "ios-DEV-PayOFF", configuration: "DebugPayOff"))
        XCTAssertEqual(c.filter { $0.supports(.android) }.count, 2)
        XCTAssertEqual(c.filter { $0.supports(.iphone) }.count, 2)
        XCTAssertFalse(Projects.needsLaunch([":android:app:runDevPayOffDebug"]))
        XCTAssertTrue(Projects.needsLaunch([":android:app:installProdDebug"]))
    }

    func testPlainAndroidProject() throws {
        try put("gradlew", "")
        try put("build.gradle", "plugins { id 'com.android.application' version '8.0' apply false }")
        try put("app/build.gradle", "android { defaultConfig { applicationId 'com.example.shop' } }")
        try put("lib/build.gradle", "plugins { id 'com.android.library' }")
        XCTAssertEqual(Projects.configs(in: root).map(\.kind), [.gradle(tasks: [":app:installDebug"], args: [])])
        XCTAssertEqual(Projects.applicationID(root: root, tasks: [":app:installDebug"]), "com.example.shop")
        try put("app/build/outputs/apk/dev/debug/output-metadata.json", #"{"applicationId":"com.example.shop.dev","variantName":"devDebug"}"#)
        try put("app/build/outputs/apk/prod/debug/output-metadata.json", #"{"applicationId":"com.example.shop","variantName":"prodDebug"}"#)
        XCTAssertEqual(Projects.applicationID(root: root, tasks: [":app:installDevDebug"]), "com.example.shop.dev")
        XCTAssertEqual(Projects.applicationID(root: root, tasks: [":app:runProdDebug"]), "com.example.shop")
        XCTAssertEqual(Projects.installTasks("Install tasks\n-----\ninstallDevDebug - Installs\ninstallDevDebugAndroidTest - x\nuninstallAll - y"), ["devDebug"])
    }

    func testFlutterProject() throws {
        try put("pubspec.yaml", "dependencies:\n  flutter:\n    sdk: flutter\n")
        try put("android/gradlew", "")
        try put("ios/Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme", scheme("Debug", app: "Runner.app"))
        XCTAssertTrue(Projects.configs(in: root).isEmpty)
        try put("example/lib/main.dart", "")
        XCTAssertEqual(Projects.configs(in: root).map(\.root), [root + "/example"])
        try put("lib/main.dart", "")
        XCTAssertEqual(Projects.configs(in: root).map(\.name), ["main.dart"])
        try put(".idea/runConfigurations/d.xml", """
        <component><configuration default="false" name="DEV · 결제 OFF" type="FlutterRunConfigurationType">
        <option name="additionalArgs" value="--dart-define=PAY=false --dart-define='NAME=a b'" /><option name="buildFlavor" value="dev" />
        <option name="filePath" value="$PROJECT_DIR$/lib/main.dart" /></configuration></component>
        """)
        XCTAssertEqual(Projects.configs(in: root).map(\.kind), [.flutter(target: root + "/lib/main.dart",
            args: ["--dart-define=PAY=false", "--dart-define=NAME=a b", "--flavor", "dev"])])
    }

    func testFlutterMachineProtocol() {
        XCTAssertEqual(FlutterEvent.parse(#"[{"event":"app.start","params":{"appId":"x1","deviceId":"d"}}]"#), .appStart(id: "x1"))
        XCTAssertEqual(FlutterEvent.parse(#"[{"event":"app.started","params":{"appId":"x1"}}]"#), .started)
        XCTAssertEqual(FlutterEvent.parse(#"[{"event":"app.log","params":{"log":"flutter: 안녕"}}]"#), .log("flutter: 안녕"))
        XCTAssertEqual(FlutterEvent.parse(#"[{"event":"app.progress","params":{"id":"1","finished":true}}]"#), .ignored)
        XCTAssertEqual(FlutterEvent.parse(#"[{"id":1,"result":{"code":1,"message":"failed"}}]"#), .log("Error: failed"))
        XCTAssertEqual(FlutterEvent.parse("lib/a.dart:1:2: Error: x"), .log("lib/a.dart:1:2: Error: x"))
        XCTAssertTrue(FlutterEvent.isNoise("I/ViewRootImpl@751d5a0[MainActivity](21377): onDraw"))
        XCTAssertFalse(FlutterEvent.isNoise("I/flutter (21377): 안녕"))
        XCTAssertFalse(FlutterEvent.isNoise("E/AndroidRuntime( 1377): FATAL EXCEPTION"))
        XCTAssertEqual(FlutterEvent.request(2, "app.stop", ["appId": "x"]), "[{\"id\":2,\"method\":\"app.stop\",\"params\":{\"appId\":\"x\"}}]\n")
    }

    func testBuildLines() {
        XCTAssertEqual(BuildLine.severity("e: file:///a/B.kt:3:1 Unresolved reference"), .error)
        XCTAssertEqual(BuildLine.severity("/a/B.swift:3:1: error: cannot find 'x'"), .error)
        XCTAssertEqual(BuildLine.severity("> Task :app:compileKotlin FAILED"), .error)
        XCTAssertEqual(BuildLine.severity("** BUILD SUCCEEDED **"), .success)
        XCTAssertEqual(BuildLine.severity("w: deprecated"), .warning)
        XCTAssertEqual(BuildLine.severity("SwiftCompile ErrorView.swift"), .normal)
        XCTAssertEqual(BuildLine.errors(in: ["a", "e: x", "1", "2", "3", "4", "5"]), "e: x\n1\n2\n3\n4")
        var f = XcodeFilter()
        let kept = ["Ld x", "note: Removed stale file", "    cd /a", "", "B.swift:1:1: error: bad", "    let x", "    ^", "", "x", "    long"].filter { f.keep($0) }
        XCTAssertEqual(kept, ["Ld x", "B.swift:1:1: error: bad", "    let x", "    ^", "", "x"])
        let json = #"[{"buildSettings":{"PRODUCT_TYPE":"com.apple.product-type.framework"}},{"buildSettings":{"PRODUCT_TYPE":"com.apple.product-type.application","TARGET_BUILD_DIR":"/d","WRAPPER_NAME":"Shop.app","PRODUCT_BUNDLE_IDENTIFIER":"com.example.shop"}}]"#
        XCTAssertEqual(Projects.product(Data(json.utf8))?.path, "/d/Shop.app")
    }

    func testPicksJDKForGradle() throws {
        XCTAssertEqual(Tools.maxJava(gradle: "8.14"), 24)
        XCTAssertEqual(Tools.maxJava(gradle: "8.12.1"), 23)
        XCTAssertEqual(Tools.maxJava(gradle: "9.0.0"), 24)
        XCTAssertEqual(Tools.maxJava(gradle: "9.6.0"), .max)
        XCTAssertEqual(Tools.maxJava(gradle: nil), .max)
        let all = [("studio", 25), ("a", 17), ("b", 21)]
        XCTAssertEqual(Tools.pickJDK(all, max: .max), "studio")
        XCTAssertEqual(Tools.pickJDK(all, max: 24), "b")
        XCTAssertEqual(Tools.pickJDK(all, max: 17), "a")
        XCTAssertEqual(Tools.pickJDK(all, max: 11), "studio")
        let dir = root + "/android/gradle/wrapper"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try "distributionUrl=https\\://services.gradle.org/distributions/gradle-8.12.1-bin.zip".write(toFile: dir + "/gradle-wrapper.properties", atomically: true, encoding: .utf8)
        XCTAssertEqual(Tools.gradleVersion(near: root), "8.12.1")
        XCTAssertEqual(Tools.gradleVersion(near: root + "/android/app"), "8.12.1")
    }
}
