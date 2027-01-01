import CryptoKit
import Foundation
import Testing
@testable import VEdit

/// Guards the rule that every change to the project format raises `ProjectFile.currentVersion`
/// (see there): a VEdit that doesn't know a setting must refuse the file.
struct ProjectFormatTests {
    /// Fingerprint of the released formats. Add a line for a new version; never change an old one.
    static let fingerprints = [
        1: "621f31784438444a",
    ]

    @Test func formatChangesRaiseTheVersion() throws {
        let schema = try SchemaRecorder.schema(of: ProjectFile.self)
        // The recorder reaches nested, optional and repeated parts, and enum cases.
        for entry in ["ProjectFile.markers: Array<Marker>", "VideoSettings.finish: PictureFinish",
                      "SpeedRamp.Point.speed: Double", "TitleOverlay.shape: ShapeGraphic", "Transition.Kind = crossDissolve, dipToBlack"] {
            #expect(schema.contains(entry), "\(entry) is missing from the schema")
        }
        let text = schema.joined(separator: "\n")
        let fingerprint = SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        #expect(Self.fingerprints[ProjectFile.currentVersion] == fingerprint, """
            The project format changed. If version \(ProjectFile.currentVersion) has been released, raise \
            ProjectFile.currentVersion and add its fingerprint here: "\(fingerprint)".
            \(text)
            """)
    }
}

/// Lists what a `Decodable` type reads ("Type.key: ValueType", "Enum = cases") by decoding it from
/// made-up values, so optional fields are found without an example that has them.
private final class SchemaRecorder {
    private var entries: Set<String> = []

    static func schema<T: Decodable>(of type: T.Type) throws -> [String] {
        let recorder = SchemaRecorder()
        _ = try recorder.value(type)
        return recorder.entries.sorted()
    }

    /// The full name, as several types have a nested `Kind` or `Point`.
    static func name(_ type: Any.Type) -> String {
        String(reflecting: type).replacing("VEdit.", with: "").replacing("Swift.", with: "")
    }

    func note(_ entry: String) { entries.insert(entry) }

    func value<T: Decodable>(_ type: T.Type) throws -> T {
        let known: Any? = switch type {
        case is UUID.Type: UUID()
        case is Data.Type: Data()
        case is Date.Type: Date()
        case is String.Type: ""
        case is Bool.Type: false
        case is Int.Type: 0
        case is Int32.Type: Int32(0)
        case is Int64.Type: Int64(0)
        case is Float.Type: Float(0)
        case is Double.Type: 0.0
        case is ColorCube.Type: Self.cube(self)
        default: nil
        }
        if let known = known as? T { return known }
        if let cases = type as? any CaseIterable.Type, let first = enumValue(cases) as? T { return first }
        return try T(from: Node(recorder: self, owner: SchemaRecorder.name(type)))
    }

    private func enumValue<E: CaseIterable>(_ type: E.Type) -> Any? {
        note("\(Self.name(type)) = " + type.allCases.map { "\($0)" }.joined(separator: ", "))
        return type.allCases.first
    }

    /// Its decoder checks that the data fits the dimension, which made-up values don't.
    private static func cube(_ recorder: SchemaRecorder) -> ColorCube? {
        _ = try? ColorCube(from: Node(recorder: recorder, owner: "ColorCube"))
        return ColorCube(name: "", dimension: 2, data: Data(count: 2 * 2 * 2 * 16))
    }

    struct Node: Decoder {
        let recorder: SchemaRecorder
        let owner: String
        var codingPath: [any CodingKey] { [] }
        var userInfo: [CodingUserInfoKey: Any] { [:] }

        func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedDecodingContainer<Key> {
            KeyedDecodingContainer(Keyed<Key>(node: self))
        }
        func unkeyedContainer() -> any UnkeyedDecodingContainer { Unkeyed(node: self) }
        func singleValueContainer() -> any SingleValueDecodingContainer { Single(node: self) }
    }

    struct Keyed<Key: CodingKey>: KeyedDecodingContainerProtocol {
        let node: Node
        var codingPath: [any CodingKey] { [] }
        var allKeys: [Key] { [] }
        func contains(_ key: Key) -> Bool { true }
        func decodeNil(forKey key: Key) -> Bool { false }
        func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
            node.recorder.note("\(node.owner).\(key.stringValue): \(SchemaRecorder.name(type))")
            return try node.recorder.value(type)
        }
        func nestedContainer<Nested: CodingKey>(keyedBy type: Nested.Type, forKey key: Key) -> KeyedDecodingContainer<Nested> {
            Node(recorder: node.recorder, owner: "\(node.owner).\(key.stringValue)").container(keyedBy: type)
        }
        func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedDecodingContainer {
            Node(recorder: node.recorder, owner: "\(node.owner).\(key.stringValue)").unkeyedContainer()
        }
        func superDecoder() -> any Decoder { node }
        func superDecoder(forKey key: Key) -> any Decoder { node }
    }

    /// A list with one element.
    struct Unkeyed: UnkeyedDecodingContainer {
        let node: Node
        var codingPath: [any CodingKey] { [] }
        var count: Int? { 1 }
        var currentIndex = 0
        var isAtEnd: Bool { currentIndex >= 1 }
        mutating func decodeNil() -> Bool { false }
        mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
            currentIndex += 1
            return try node.recorder.value(type)
        }
        mutating func nestedContainer<Nested: CodingKey>(keyedBy type: Nested.Type) -> KeyedDecodingContainer<Nested> {
            currentIndex += 1
            return node.container(keyedBy: type)
        }
        mutating func nestedUnkeyedContainer() -> any UnkeyedDecodingContainer {
            currentIndex += 1
            return node.unkeyedContainer()
        }
        mutating func superDecoder() -> any Decoder { node }
    }

    struct Single: SingleValueDecodingContainer {
        let node: Node
        var codingPath: [any CodingKey] { [] }
        func decodeNil() -> Bool { false }
        func decode<T: Decodable>(_ type: T.Type) throws -> T { try node.recorder.value(type) }
    }
}
