import Foundation

/// xcodebuild prints hundreds of build lines; the app shows only the latest one as "what is happening now".
/// The CLI turns such a line into `progress: Compiling Foo.swift (codeStudio)` and prints that.
public enum BuildProgress {
    public static let prefix = "progress: "

    private static let verbs = [
        "SwiftCompile": "Compiling", "CompileC": "Compiling", "CompileSwiftSources": "Compiling", "CompileAssetCatalog": "Assets",
        "CompileStoryboard": "Storyboard", "Ld": "Linking", "CodeSign": "Signing", "ProcessInfoPlistFile": "Info.plist",
        "CopySwiftLibs": "Copying Swift libraries", "GenerateDSYMFile": "Debug symbols", "RegisterExecutionPolicyException": "Registering",
    ]

    /// `SwiftCompile normal arm64 /x/Foo.swift (in target 'App' from project 'App')` -> `progress: Compiling Foo.swift (App)`.
    /// Nil for any other line, so the CLI keeps hiding it.
    public static func line(from output: String) -> String? {
        let words = output.split(separator: " ", omittingEmptySubsequences: true)
        guard let first = words.first, let verb = verbs[String(first)] else { return nil }
        let file = words.dropFirst().first { $0.hasPrefix("/") }.map { String($0.split(separator: "/").last ?? "") }
        let target = output.range(of: "(in target '").flatMap { start -> String? in
            let rest = output[start.upperBound...]
            return rest.firstIndex(of: "'").map { String(rest[..<$0]) }
        }
        let what = [file, target.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        return prefix + (what.isEmpty ? verb : "\(verb) \(what)")
    }

    /// The text after the prefix when `line` is a progress line.
    public static func detail(in line: String) -> String? {
        line.hasPrefix(prefix) ? String(line.dropFirst(prefix.count)) : nil
    }
}
