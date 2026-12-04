import Foundation
import SwiftParser
import SwiftSyntax

// Inspect declarations, including inactive #if branches, without running Pacemark.
final class StorageSyntax: SyntaxVisitor {
    var declarations: [String: [(String, ExprSyntax)]] = [:]
    var reads: [(String, String, ExprSyntax)] = []
    var types: [String: [(name: String, type: String)]] = [:]
    var supportPaths = false
    var decodesStoredData = false
    var decodedTypes: Set<String> = []
    var setupPaths: Set<String> = []
    var defaultsNames: Set<String> = []
    var file = ""

    private func typeName(_ node: some SyntaxProtocol) -> String {
        var names: [String] = []
        var current: Syntax? = Syntax(node)
        while let item = current {
            if let item = item.as(StructDeclSyntax.self) { names.append(item.name.text) }
            if let item = item.as(ClassDeclSyntax.self) { names.append(item.name.text) }
            if let item = item.as(EnumDeclSyntax.self) { names.append(item.name.text) }
            if let item = item.as(ExtensionDeclSyntax.self) { names.append(item.extendedType.trimmedDescription) }
            current = item.parent
        }
        return names.reversed().joined(separator: ".")
    }

    private func declare(_ name: String, _ value: ExprSyntax, in node: some SyntaxProtocol) {
        let type = typeName(node)
        // A file-local declaration can share a name with another type's key.
        declarations[name, default: []].append(("\(file):\(type)", value))
    }

    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        let names = node.inheritanceClause?.inheritedTypes.map { $0.type.trimmedDescription } ?? []
        guard names.contains("Codable") || names.contains("Decodable") || names.contains("Encodable")
                || binaryHistoryTypes.contains(node.name.text) else {
            return .visitChildren
        }
        let type = typeName(node)
        let fields = node.memberBlock.members.compactMap { $0.decl.as(VariableDeclSyntax.self) }
            .filter { !$0.modifiers.contains { ["static", "class"].contains($0.name.text) } }
            .flatMap(\.bindings)
            .filter { binding in
                guard let accessors = binding.accessorBlock?.accessors else { return true }
                return accessors.as(AccessorDeclListSyntax.self)?.allSatisfy {
                    ["willSet", "didSet"].contains($0.accessorSpecifier.text)
                } == true
            }
        let coding = node.memberBlock.members.compactMap { $0.decl.as(EnumDeclSyntax.self) }
            .first { $0.name.text == "CodingKeys" }
        var wireNames: [String: String] = [:]
        if let coding {
            for member in coding.memberBlock.members {
                for element in member.decl.as(EnumCaseDeclSyntax.self)?.elements ?? [] {
                    wireNames[element.name.text] = element.rawValue.map { stringValue($0.value) } ?? element.name.text
                }
            }
        }
        types[type, default: []] += fields.map { binding in
            let name = binding.pattern.trimmedDescription
            let wire = wireNames.removeValue(forKey: name) ?? name
            // Keep stored properties as well as coding-only fields used by custom encoders.
            let inferred = binding.initializer?.value.as(FunctionCallExprSyntax.self)?.calledExpression.trimmedDescription
            return (wire, binding.typeAnnotation?.type.trimmedDescription ?? inferred ?? "")
        }
        types[type, default: []] += wireNames.values.map { ($0, "") }
        return .visitChildren
    }

    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        guard node.inheritanceClause?.inheritedTypes.contains(where: { $0.type.trimmedDescription == "Codable" }) == true else {
            return .visitChildren
        }
        let cases = node.memberBlock.members.compactMap { $0.decl.as(EnumCaseDeclSyntax.self) }.flatMap(\.elements)
        types[typeName(node)] = cases.flatMap { item in
            (item.parameterClause?.parameters ?? []).enumerated().map { index, parameter in
                let name = parameter.firstName?.text ?? "_\(index)"
                return ("\(item.name.text).\(name)", parameter.type.trimmedDescription)
            }
        }
        return .visitChildren
    }

    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        for binding in node.bindings {
            let name = binding.pattern.trimmedDescription
            if binding.typeAnnotation?.type.trimmedDescription == "UserDefaults" { defaultsNames.insert(name) }
            if let value = binding.initializer?.value {
                declare(name, value, in: node)
                if typeName(node) == "Preferences.Key" { record("defaults", value, in: node) }
            }
            if name == "autosaveName",
               let getter = binding.accessorBlock?.accessors.as(CodeBlockItemListSyntax.self),
               let value = getter.last?.item.as(ReturnStmtSyntax.self)?.expression ?? getter.last?.item.as(ExprSyntax.self) {
                declare(name, value, in: node)
            }
        }
        for element in node.attributes {
            guard let attribute = element.as(AttributeSyntax.self),
                  attribute.attributeName.trimmedDescription == "AppStorage",
                  let value = attribute.arguments?.as(LabeledExprListSyntax.self)?.first?.expression else { continue }
            record("defaults", value, in: node)
        }
        return .visitChildren
    }

    override func visit(_ node: FunctionParameterSyntax) -> SyntaxVisitorContinueKind {
        if node.type.trimmedDescription == "UserDefaults" { defaultsNames.insert((node.secondName ?? node.firstName).text) }
        if let value = node.defaultValue?.value {
            declare((node.secondName ?? node.firstName).text, value, in: node)
        }
        return .visitChildren
    }

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        if let body = node.body, body.statements.count == 1,
           let statement = body.statements.first?.item {
            if let value = statement.as(ExprSyntax.self) ?? statement.as(ReturnStmtSyntax.self)?.expression {
                declare(node.name.text, value, in: node)
            }
        }
        if typeName(node) == "Preferences.Key", let statement = node.body?.statements.first?.item,
           let value = statement.as(ExprSyntax.self) ?? statement.as(ReturnStmtSyntax.self)?.expression {
            record("defaults", value, in: node)
        }
        return .visitChildren
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        let member = node.calledExpression.as(MemberAccessExprSyntax.self)
        let function = member?.declName.baseName.text ?? node.calledExpression.trimmedDescription
        let receiver = member?.base?.trimmedDescription ?? ""
        if function == "decode", receiver == "JSONDecoder()", decodesStoredData,
           let type = node.arguments.first?.expression.trimmedDescription {
            decodedTypes.formUnion(type.replacingOccurrences(of: ".self", with: "").split {
                !$0.isLetter && !$0.isNumber && $0 != "." && $0 != "_"
            }.map(String.init))
        }
        if receiver.lowercased().hasSuffix("defaults") || receiver.hasPrefix("UserDefaults.") || defaultsNames.contains(receiver) {
            for arg in node.arguments where arg.label?.text == "forKey" || arg.label?.text == "keyPrefix" {
                let value = arg.expression
                // Registry forwarding is checked at the wrapper call sites. QA launch
                // arguments seed only in-memory settings.
                if value.trimmedDescription == "key", ["AccountRegistry", "AppComposition"].contains(typeName(node)) { continue }
                if value.trimmedDescription == "key",
                   let loop = node.ancestors.compactMap({ $0.as(ForStmtSyntax.self) }).first,
                   let array = loop.sequence.as(ArrayExprSyntax.self) {
                    for element in array.elements { record("defaults", element.expression, in: node) }
                } else {
                    record("defaults", value, in: node)
                }
            }
        }
        if ["loadJSON", "saveJSON"].contains(function), typeName(node) == "AccountRegistry",
           let arg = node.arguments.first(where: { $0.label?.text == "key" }) {
            record("defaults", arg.expression, in: node)
        }
        if supportPaths, let value = node.arguments.first?.expression {
            switch function {
            case "appendingPathComponent" where !["name", "$0"].contains(value.trimmedDescription):
                record("support", value, in: node)
            case "appendingPathExtension":
                record("support-extension", value, in: node)
            case "FileUsageHistoryPersistence", "init":
                if let prefix = node.arguments.first(where: { $0.label?.text == "temporaryPrefix" }) {
                    record("support-temp-prefix", prefix.expression, in: node)
                }
            default: break
            }
        }
        return .visitChildren
    }

    override func visit(_ node: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
        let parts = Array(node.elements)
        if parts.count == 3, parts[1].is(AssignmentExprSyntax.self),
           parts[0].as(MemberAccessExprSyntax.self)?.declName.baseName.text == "autosaveName" {
            record("status-item", parts[2], in: node)
        }
        // The setup handoff uses a validated generation suffix on these two paths.
        if file == "AccountStorage.swift", let prefix = parts.first?.trimmedDescription,
           ["marker.pendingPath", "marker.completedPath"].contains(prefix), parts.count >= 3,
           parts[1].as(BinaryOperatorExprSyntax.self)?.operator.text == "+", parts[2].is(StringLiteralExprSyntax.self) {
            let suffix = stringValue(parts[2])
            let generation = parts.count == 5 ? "{\(parts[4].trimmedDescription)}" : ""
            setupPaths.insert("{\(prefix)}\(suffix)\(generation)")
        }
        return .visitChildren
    }

    override func visit(_ node: SubscriptCallExprSyntax) -> SyntaxVisitorContinueKind {
        if file == "PacemarkImport.swift", node.calledExpression.trimmedDescription == "destination",
           let key = node.arguments.first?.expression, key.trimmedDescription != "$0.key" {
            record("defaults", key, in: node)
        }
        if file == "ClaudeUsageWorkspace.swift", node.calledExpression.trimmedDescription == "settings",
           let key = node.arguments.first?.expression {
            record("support-field", key, in: node)
        }
        return .visitChildren
    }

    override func visit(_ node: DictionaryElementSyntax) -> SyntaxVisitorContinueKind {
        if node.key.trimmedDescription.hasPrefix("kSecAttrService") {
            if node.value.trimmedDescription != "provider.keychainService" {
                record("keychain", node.value, in: node)
            }
        }
        return .visitChildren
    }

    override func visit(_ node: ReturnStmtSyntax) -> SyntaxVisitorContinueKind {
        if typeName(node) == "APIKeyProvider", let value = node.expression {
            var parent = node.parent
            while let item = parent {
                if let binding = item.as(PatternBindingSyntax.self), binding.pattern.trimmedDescription == "keychainService" {
                    record("keychain", value, in: node)
                    break
                }
                parent = item.parent
            }
        }
        return .visitChildren
    }

    private func record(_ kind: String, _ value: ExprSyntax, in node: some SyntaxProtocol) {
        reads.append((kind, "\(file):\(typeName(node))", value))
    }

    private func stringValue(_ expression: ExprSyntax, resolve: ((ExprSyntax) -> String?)? = nil) -> String {
        guard let literal = expression.as(StringLiteralExprSyntax.self) else { return expression.trimmedDescription }
        return literal.segments.map { segment in
            if let text = segment.as(StringSegmentSyntax.self) { return text.content.text }
            guard let value = segment.as(ExpressionSegmentSyntax.self)?.expressions.first?.expression else { return "" }
            return resolve?(value) ?? "{\(value.trimmedDescription)}"
        }.joined()
    }

    func resolve(_ expression: ExprSyntax, scope: String, depth: Int = 0) -> Set<String> {
        guard depth < 8 else { return [] }
        if expression.is(StringLiteralExprSyntax.self) {
            return [stringValue(expression) { value in
                // Resolve constants in a template; preserve the names of runtime components.
                let values = self.resolve(value, scope: scope, depth: depth + 1)
                return values.count == 1 ? values.first : nil
            }]
        }
        let reference = expression.as(FunctionCallExprSyntax.self)?.calledExpression ?? expression
        if reference.trimmedDescription == "safePathComponent" { return ["{\(expression.trimmedDescription)}"] }
        let parts = reference.trimmedDescription.split(separator: ".").map(String.init)
        guard let name = parts.last, let candidates = declarations[name] else { return [] }
        if parts.count > 1, let owner = parts.dropLast().last, owner != "Self" {
            let qualified = candidates.filter { $0.0.hasSuffix(":\(owner)") || $0.0.hasSuffix(".\(owner)") }
            if !qualified.isEmpty {
                return Set(qualified.flatMap { resolve($0.1, scope: $0.0, depth: depth + 1) })
            }
        }
        let local = candidates.filter { $0.0 == scope }
        let fileLocal = candidates.filter { $0.0.split(separator: ":").first == scope.split(separator: ":").first }
        let best = !local.isEmpty ? local : !fileLocal.isEmpty ? fileLocal : candidates
        if name == "key", scope.hasSuffix(":UserDefaultsCLIExecutableHintStore"), let function = best.first(where: { $0.1.is(StringLiteralExprSyntax.self) }) {
            return resolve(function.1, scope: function.0, depth: depth + 1)
        }
        guard best.count == 1 else { return [] }
        return Set(best.flatMap { resolve($0.1, scope: $0.0, depth: depth + 1) })
    }

    func fields(reachableFrom roots: Set<String>) -> [String: String] {
        var remaining = roots
        var visited: Set<String> = []
        var fields: [String: String] = [:]
        while let type = remaining.popFirst() {
            guard visited.insert(type).inserted, let members = types[type] else { continue }
            for field in members {
                fields["\(type).\(field.name)"] = field.type
                for name in field.type.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "." && $0 != "_" }) {
                    let owners = type.split(separator: ".")
                    let choices = stride(from: owners.count, through: 0, by: -1).map {
                        (owners.prefix($0) + [name]).joined(separator: ".")
                    }
                    if let known = choices.first(where: { types[$0] != nil }) {
                        remaining.insert(known)
                    } else {
                        let matching = types.keys.filter { $0.hasSuffix(".\(name)") }
                        if matching.count == 1, let known = matching.first { remaining.insert(known) }
                    }
                }
            }
        }
        return fields
    }
}

private extension SyntaxProtocol {
    var ancestors: [Syntax] {
        var result: [Syntax] = []
        var current = parent
        while let node = current {
            result.append(node)
            current = node.parent
        }
        return result
    }
}

// Helpers that get their Application Support root from another file, or build it
// from a home URL. Root lookups via FileManager are recognized in any source file.
let supportHelpers: Set<String> = ["DevCaptureCommand.swift", "ExpiringResetAutomation.swift", "ExpiringResetLedger.swift"]

// The history codec is binary and does not declare Codable conformances.
let binaryHistoryTypes: Set<String> = ["UsageHistoryState", "HistorySeries", "HistoryCycle", "HistoryCycleSummary",
                                       "HistoryPlateau", "HistoryBin", "PlateauRecord", "BinRecord"]

// Entry types for stored bundles, including old schemas still read during upgrades.
let bundleTypes: Set<String> = [
    "MenuBarMeterSelection", "PaceSettings", "ReminderRule", "WarmUpSettings", "WarmUpLedger",
    "PersistedAccount", "BorrowedHomeDecisions", "T3CodexHome", "AntigravityStoppedClient",
    "StoredEnvelope", "LegacyStoredSnapshot", "DefaultLoginRecordsCodec.EncodedEnvelope",
    "BankedResetAcknowledgements.Stored", "BankedResetNotificationBaseline.Stored",
    "UseItUpLedger.Stored", "StoredLedger", "SignOutRecord.Stored",
    "SignOutNotificationState", "SessionReliabilityRecord.Stored", "ProbeFailureRecord.Entry",
    "ExpiringResetLedger.State", "DemoCapture",
]

let scanner = StorageSyntax(viewMode: .sourceAccurate)
let arguments = CommandLine.arguments.dropFirst()
for path in arguments where path != "--types" {
    scanner.file = URL(fileURLWithPath: path).lastPathComponent
    let source = try String(contentsOfFile: path, encoding: .utf8)
    scanner.supportPaths = source.contains(".applicationSupportDirectory") || supportHelpers.contains(scanner.file)
    scanner.decodesStoredData = scanner.supportPaths || source.contains("defaults.data(forKey:")
    scanner.walk(Parser.parse(source: source))
}

var records = Set(scanner.setupPaths.map { "support\t\($0)" })
var unresolved: Set<String> = []
for (kind, scope, value) in scanner.reads {
    let resolved = scanner.resolve(value, scope: scope)
    if resolved.isEmpty {
        unresolved.insert("\(kind)\t\(scope)\t\(value.trimmedDescription)")
    }
    for key in resolved {
        if kind == "support-field" {
            records.insert("field\tsettings.local.json.\(key)" + (arguments.contains("--types") ? "\tBool" : ""))
        } else if kind == "status-item" {
            records.insert("platform\tNSStatusItem Preferred Position \(key)")
        } else {
            records.insert("\(kind)\t\(key)")
        }
    }
}
for type in bundleTypes where scanner.types[type] == nil {
    unresolved.insert("field root\t\(type)")
}
let fields = scanner.fields(reachableFrom: bundleTypes.union(scanner.decodedTypes).union(binaryHistoryTypes))
records.formUnion(fields.map { key, type in
    arguments.contains("--types") ? "field\t\(key)\t\(type)" : "field\t\(key)"
})
for record in records.sorted() { print(record) }
for missing in unresolved.sorted() { print("unresolved\t\(missing)") }
