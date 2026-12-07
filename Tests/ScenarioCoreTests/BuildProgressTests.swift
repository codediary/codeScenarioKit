import Testing
@testable import ScenarioCore

@Suite struct BuildProgressTests {
    @Test func compileLineShowsFileAndTarget() {
        let line = "SwiftCompile normal arm64 /Users/me/App/Foo.swift (in target 'App' from project 'App')"
        #expect(BuildProgress.line(from: line) == "progress: Compiling Foo.swift (App)")
    }

    @Test func linkLineHasNoFileWhenNoPath() {
        #expect(BuildProgress.line(from: "Ld /x/Build/App.app/Contents/MacOS/App normal (in target 'App' from project 'App')")
            == "progress: Linking App (App)")
    }

    @Test func otherLinesStayHidden() {
        #expect(BuildProgress.line(from: "    cd /Users/me/App") == nil)
        #expect(BuildProgress.line(from: "Test Case '-[A b]' started.") == nil)
    }

    @Test func detailStripsThePrefix() {
        #expect(BuildProgress.detail(in: "progress: Compiling Foo.swift (App)") == "Compiling Foo.swift (App)")
        #expect(BuildProgress.detail(in: "other") == nil)
    }
}
