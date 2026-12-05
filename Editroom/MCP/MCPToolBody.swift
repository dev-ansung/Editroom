import Foundation

/// One tool agents can call: its definition (what tools/list shows, including the input schema its arguments are
/// checked against before it runs) and what it does. Each group of tools lists its types in `MCPTools.all`.
@MainActor
protocol MCPToolBody {
    static var definition: [String: Any] { get }
    var call: MCPTools.Call { get }
    init(call: MCPTools.Call)
    func run() async throws -> [[String: Any]]
}

extension MCPTools {
    /// Behaviours newer builds have that agents can't tell from the tool list, by name. Names are never reused or renamed.
    static let capabilities = ["stacked_transitions", "transform_keyframes", "timing_keeps_keyframes", "argument_checking", "param_bounds"]
}

extension MCPToolBody {
    static var toolName: String { definition["name"] as? String ?? "" }

    var name: String { call.name }
    var args: [String: Any] { call.args }
    var model: EditorModel { call.model }
    var client: MCPServer.Client? { call.client }
    var draft: MCPDraft? { call.draft }
    var who: String { call.who }
    /// The project as it was when the call came in.
    var p: Project { call.project }

    /// The project as it is now: the Magic draft's while there is one.
    func now() -> Project { draft?.project ?? model.project }
    func notInMagic() throws {
        if draft != nil { throw MCPToolError("\(name) isn't available while making a Magic edit.") }
    }
    func text(_ s: String) -> [[String: Any]] { [["type": "text", "text": s]] }
    func json(_ v: Any) -> [[String: Any]] {
        let d = (try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return text(String(data: d, encoding: .utf8) ?? "{}")
    }
}

extension MCPTools {
    /// One call of a tool: its arguments, and the editor and agent it's for.
    struct Call {
        let name: String
        let args: [String: Any]
        let model: EditorModel
        let client: MCPServer.Client?
        let draft: MCPDraft?
        let project: Project
        var who: String { client?.name ?? "Agent" }
    }

    static let all: [any MCPToolBody.Type] = projectTools + mediaTools + timelineTools + lookTools
    static let registry: [String: any MCPToolBody.Type] = Dictionary(all.map { ($0.toolName, $0) }) { first, _ in first }
    static let definitions: [[String: Any]] = all.map { $0.definition }

    static func call(_ name: String, _ args: [String: Any], model: EditorModel, client: MCPServer.Client?,
                     draft: MCPDraft? = nil) async throws -> [[String: Any]] {
        draft?.called(name)
        guard let tool = registry[name] else { throw MCPToolError("No tool called \(name).") }
        let args = try checked(args, for: tool.definition)
        let call = Call(name: name, args: args, model: model, client: client, draft: draft, project: draft?.project ?? model.project)
        return try await tool.init(call: call).run()
    }

    /// The arguments with nulls left out, after checking them against the tool's input schema: every name is one it
    /// takes, every required one is there, each has the declared type, and a value from a list is one of the list's.
    static func checked(_ args: [String: Any], for definition: [String: Any]) throws -> [String: Any] {
        let schema = definition["inputSchema"] as? [String: Any] ?? [:]
        let props = schema["properties"] as? [String: [String: Any]] ?? [:]
        let given = args.filter { !($0.value is NSNull) }
        let unknown = given.keys.filter { props[$0] == nil }.sorted()
        if !unknown.isEmpty {
            let takes = props.keys.sorted().joined(separator: ", ")
            throw MCPToolError("\(unknown.joined(separator: ", ")) isn't an argument of this tool. It takes \(takes.isEmpty ? "none" : takes).")
        }
        for key in (schema["required"] as? [String] ?? []) where given[key] == nil {
            throw MCPToolError("\(key) is needed.")
        }
        for (key, value) in given {
            let prop = props[key] ?? [:]
            if let type = prop["type"] as? String, !matches(value, type) {
                throw MCPToolError("\(key) should be \(type == "integer" || type == "object" || type == "array" ? "an" : "a") \(type).")
            }
            if let allowed = prop["enum"] as? [String], let v = value as? String, !allowed.contains(v) {
                throw MCPToolError("\(key) is one of \(allowed.joined(separator: ", ")).")
            }
        }
        return given
    }

    private static func matches(_ value: Any, _ type: String) -> Bool {
        let isBool = CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
        switch type {
        case "string": return value is String
        case "boolean": return isBool
        case "number": return !isBool && (value is Double || value is Int)
        case "integer":
            guard !isBool, let d = (value as? Double) ?? (value as? Int).map(Double.init) else { return false }
            return d.rounded() == d
        case "array": return value is [Any]
        case "object": return value is [String: Any]
        default: return true
        }
    }
}
