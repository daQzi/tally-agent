import CryptoKit
import Foundation

// Shared by the macOS host and iOS companion. Sign the original bytes, never a
// re-encoded dictionary: key order and Unicode escaping vary across platforms.
public struct StudioEnvelope: Codable {
    public let key, body, signature: String
    public static func message(_ session: String, _ body: String) -> Data {
        Data("Tally/Studio/1\n\(session)\n\(body)".utf8)
    }
    public init(key: String, body: String, signature: String) {
        self.key = key; self.body = body; self.signature = signature
    }
}

public struct StudioCommand: Codable {
    public var op: String
    public var serial: Int
    public var id, pin, run, name, preset, text, model, skill, target, action: String?
    public var bundle, window, pid, keyword: String?
    public init(_ op: String, serial: Int) { self.op = op; self.serial = serial }
}

public struct StudioSession {
    public let nonce = UUID().uuidString
    public private(set) var serial = 0
    public private(set) var identity = ""
    public init() {}

    public mutating func verify(_ data: Data) -> StudioCommand? {
        let decoder = JSONDecoder()
        guard data.count < 24000, let envelope = try? decoder.decode(StudioEnvelope.self, from: data),
              let bytes = Data(base64Encoded: envelope.key), bytes.count == 65,
              let key = try? P256.Signing.PublicKey(x963Representation: bytes),
              let der = Data(base64Encoded: envelope.signature),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: der),
              key.isValidSignature(signature, for: StudioEnvelope.message(nonce, envelope.body)),
              let command = try? decoder.decode(StudioCommand.self, from: Data(envelope.body.utf8)),
              command.serial > serial, command.serial < Int.max else { return nil }
        let fingerprint = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard identity.isEmpty || identity == fingerprint else { return nil }
        identity = fingerprint; serial = command.serial
        return command
    }
}

public struct StudioRecipe: Codable, Identifiable, Equatable {
    public let id, name, preset, text, model, skill: String
    public init(id: String, name: String, preset: String, text: String = "", model: String = "", skill: String = "") {
        self.id = id; self.name = name; self.preset = preset; self.text = text; self.model = model; self.skill = skill
    }
}

public struct StudioWindow: Codable, Identifiable, Equatable {
    public let id, name, run, model, skill: String
    public let active: Bool
    public init(id: String, name: String, run: String, model: String, skill: String, active: Bool) {
        self.id = id; self.name = name; self.run = run; self.model = model; self.skill = skill; self.active = active
    }
}

public struct StudioNote: Codable, Identifiable, Equatable {
    public let id, name, text: String
    public init(id: String, name: String, text: String) { self.id = id; self.name = name; self.text = text }
}

public struct StudioTurn: Codable, Equatable {
    public let pin, run, question, answer: String
    public init(pin: String, run: String, question: String, answer: String) {
        self.pin = pin; self.run = run; self.question = question; self.answer = answer
    }
}

public struct StudioPlan: Codable, Identifiable, Equatable {
    public let id, source, target, text, action: String
    public var approval = "", evidence = ""
    public init(id: String, source: String, target: String, text: String, action: String) {
        self.id = id; self.source = source; self.target = target; self.text = text; self.action = action
    }
}

public struct StudioState: Codable, Equatable {
    public let nonce: String
    public var status = "", fingerprint = "", result = ""
    public var serial = 0
    public var busy = false, customModel = false
    public var models: [String] = []
    public var skills: [String: String] = [:]
    public var presets: [StudioRecipe] = [], recipes: [StudioRecipe] = []
    public var windows: [StudioWindow] = []
    public var notes: [StudioNote] = []
    public var turns: [StudioTurn] = []
    public var plans: [StudioPlan] = []
    public init(nonce: String) { self.nonce = nonce }
}
