import Foundation

/// A reusable list of steps, `codeScenarios/fragments/<name>.fragment.json`. A scenario pulls it in with an `include` step.
public struct Fragment: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var name: String
    public var steps: [Step]
}

public struct FragmentError: Error, CustomStringConvertible, Equatable {
    public let description: String
}

public extension Scenario {
    /// How many `include`s may nest: the scenario's own is level 1, one inside a fragment level 2.
    static let maxIncludeDepth = 3

    /// The folder to look fragments up in: `fragments` next to the nearest `codeScenarios` folder above the file, else next to the file.
    static func fragmentsDirectory(for file: URL) -> URL {
        var dir = file.deletingLastPathComponent()
        while dir.path != "/" {
            if dir.lastPathComponent == "codeScenarios" { return dir.appending(path: "fragments") }
            dir = dir.deletingLastPathComponent()
        }
        return file.deletingLastPathComponent().appending(path: "fragments")
    }

    /// The scenario with every `include` step replaced by the fragment's steps, so the runner (which on an iPhone cannot read
    /// Mac paths) never sees one. Fragment steps use this scenario's `${vars}`.
    func expandingIncludes(fragmentsDirectory: URL) throws -> Scenario {
        var copy = self
        var guards = 0
        copy.steps = try Self.expand(steps, in: fragmentsDirectory, stack: [], guards: &guards)
        return copy
    }

    private static func expand(_ steps: [Step], in directory: URL, stack: [String], guards: inout Int) throws -> [Step] {
        var out: [Step] = []
        for (i, step) in steps.enumerated() {
            guard step.action == .include else { out.append(step); continue }
            let place = (stack + ["step \(i + 1)"]).joined(separator: " > ")
            guard let name = step.name, !name.isEmpty else { throw FragmentError(description: "\(place) (include): missing name") }
            guard step.id == nil, step.idPrefix == nil, step.label == nil, step.labelPrefix == nil else {
                throw FragmentError(description: "\(place) (include \(name)): takes no selector (id, idPrefix, label, labelPrefix)")
            }
            // A name is a file name: no folders, so an include cannot read outside the fragments folder.
            guard name.allSatisfy({ $0.isLetter || $0.isNumber || "-_.".contains($0) }), !name.hasPrefix(".") else {
                throw FragmentError(description: "\(place) (include \(name)): a fragment name has letters, digits, - _ . only")
            }
            guard !stack.contains(name) else {
                throw FragmentError(description: "\(place) (include \(name)): cycle \((stack + [name]).joined(separator: " > "))")
            }
            guard stack.count < maxIncludeDepth else {
                throw FragmentError(description: "\(place) (include \(name)): more than \(maxIncludeDepth) levels of include")
            }
            let url = directory.appending(path: "\(name).fragment.json")
            guard let data = try? Data(contentsOf: url) else {
                throw FragmentError(description: "\(place) (include \(name)): missing fragment, expected \(url.path)")
            }
            let fragment: Fragment
            do { fragment = try JSONDecoder().decode(Fragment.self, from: data) } catch {
                throw FragmentError(description: "\(place) (include \(name)): \(error)")
            }
            guard fragment.schemaVersion == supportedSchemaVersion else {
                throw FragmentError(description: "\(place) (include \(name)): schemaVersion \(fragment.schemaVersion) is not supported (expected \(supportedSchemaVersion))")
            }
            var expanded = try expand(fragment.steps, in: directory, stack: stack + [name], guards: &guards)
            // `unless` on the include: the whole fragment is skipped when it holds (checked once, by the runner).
            if let unless = step.unless {
                guards += 1
                let outer = IncludeGuard(id: guards, unless: unless)
                for i in expanded.indices { expanded[i].includeGuards = [outer] + (expanded[i].includeGuards ?? []) }
            }
            out += expanded
        }
        return out
    }
}
