import Foundation
import Testing
@testable import TalkieKit

@Suite("Talkie create contract")
struct TalkieCreateContractTests {
    @Test("accepts a versioned CLI note request")
    func acceptsNote() throws {
        let data = Data("""
        {
          "schemaVersion": 1,
          "type": "note",
          "data": { "markdown": "# Product lens", "title": "Morning memo" },
          "origin": { "kind": "cli" },
          "idempotencyKey": "cli:test"
        }
        """.utf8)

        let request = try TalkieCreateRequest.decodeAndValidate(data)

        #expect(request.type == .note)
        #expect(request.data.title == "Morning memo")
        #expect(request.idempotencyKey == "cli:test")
        #expect(try request.requestFingerprint().count == 64)
    }

    @Test("rejects persistence-controlled fields")
    func rejectsPersistenceFields() throws {
        let data = Data("""
        {
          "schemaVersion": 1,
          "type": "note",
          "data": { "markdown": "Hello", "id": "60E59E7C-2D61-41A0-8249-41E1AA915307" },
          "origin": { "kind": "cli" },
          "idempotencyKey": "cli:test"
        }
        """.utf8)

        #expect(throws: TalkieCreateValidationError.unknownField("data.id")) {
            try TalkieCreateRequest.decodeAndValidate(data)
        }
    }

    @Test("workflow notes require durable memo provenance")
    func workflowRequiresSource() throws {
        let id = UUID()
        let request = TalkieCreateRequest(
            data: TalkieCreateNoteData(markdown: "Hello"),
            origin: TalkieCreateOrigin(kind: .workflow, workflowId: id, runId: id, stepId: id),
            idempotencyKey: "workflow:test"
        )

        #expect(throws: TalkieCreateValidationError.workflowRequiresSource) {
            try request.validated()
        }
    }
}
