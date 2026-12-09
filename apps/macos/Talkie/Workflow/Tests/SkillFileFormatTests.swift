//
//  SkillFileFormatTests.swift
//  Talkie macOS
//
//  Lightweight debug-command tests for .skill.md parsing.
//

import Foundation

enum SkillFileFormatTests {
    static func runAll() {
        TalkieConsole.info("🧪 Running SkillFileFormat tests...")
        testAtomicSkillRoundTrip()
        testFrontmatterOnlyParsesWithEmptySteps()
        testBodyOnlyThrows()
        testBundledStarterRoundTrips()
        testBundledProductizeMemoStarter()
        testLibraryNoteUsesFirstClassCreateStep()
        testSaveFileRemainsAFileStep()
        testCodeWorkspaceCodableCompatibility()
        testSimpleCodeWorkflowPreservesDomainFields()
        testFlatFileIdentityIsStableAcrossReloads()
        testEditorAdoptionLedgerRoundTrip()
        testMalformedEditorAdoptionLedgerFailsClosed()
        TalkieConsole.info("✅ SkillFileFormat tests completed")
    }

    private static func testAtomicSkillRoundTrip() {
        let markdown = """
        ---
        id: 00000000-0000-0000-0000-000000000011
        name: Daily Standup
        description: Three bullets, Claude tightens the language, posted to #standup before you stand up.
        icon: person.3.fill
        color: blue
        isEnabled: true
        ---

        WHEN voice "standup"

        WITH dictation
              ↳ three bullets

        DO   slack.post
              ↳ channel: #standup
              ↳ polish: claude.tighten

        THEN voice ack
        """

        do {
            let definition = try parseSkillFile(markdown)
            expect(definition.name == "Daily Standup", "Expected parsed name")
            expect(definition.steps.map(\.type) == [.trigger, .transcribe, .llm, .webhook, .speak], "Expected trigger → transcribe → llm → webhook → speak")

            guard case .webhook(let webhook) = definition.steps[3].config else {
                fail("Expected Slack webhook step")
                return
            }
            expect(webhook.url == SkillFileFormat.slackWebhookURLPlaceholder, "Expected Slack webhook UserDefaults placeholder")
            expect(webhook.bodyTemplate?.contains("{{PREVIOUS_OUTPUT_JSON}}") == true, "Expected JSON-safe previous output placeholder")

            let serialized = serializeSkill(definition)
            let reparsed = try parseSkillFile(serialized)
            let reserialized = serializeSkill(reparsed)
            expect(serialized == reserialized, "Expected canonical serialize(parse(x)) to be stable")
            TalkieConsole.info("  ✓ atomic skill round-trip")
        } catch {
            fail("Atomic skill round-trip threw: \(error)")
        }
    }

    private static func testFrontmatterOnlyParsesWithEmptySteps() {
        let markdown = """
        ---
        name: Empty Skill
        description: Metadata only.
        icon: wand.and.stars
        color: teal
        isEnabled: true
        ---
        """

        do {
            let definition = try parseSkillFile(markdown)
            expect(definition.name == "Empty Skill", "Expected metadata-only name")
            expect(definition.steps.isEmpty, "Expected no steps")
            TalkieConsole.info("  ✓ frontmatter-only parses with empty steps")
        } catch {
            fail("Frontmatter-only parse threw: \(error)")
        }
    }

    private static func testBodyOnlyThrows() {
        do {
            _ = try parseSkillFile("WHEN voice \"standup\"\nDO slack.post")
            fail("Expected body-only file to throw")
        } catch SkillFileFormatError.missingFrontmatter {
            TalkieConsole.info("  ✓ body-only file throws missingFrontmatter")
        } catch {
            fail("Expected missingFrontmatter, got: \(error)")
        }
    }

    private static func testBundledStarterRoundTrips() {
        let bundledStarters = SkillStarterLoader.loadBundledStarters()
        expect(!bundledStarters.isEmpty, "Expected at least one bundled starter")

        for starter in bundledStarters.values.sorted(by: { $0.fileName < $1.fileName }) {
            do {
                let markdown = try String(contentsOf: starter.fileURL, encoding: .utf8)
                let definition = try parseSkillFile(markdown)
                let serialized = serializeSkill(definition)
                let reparsed = try parseSkillFile(serialized)
                let reserialized = serializeSkill(reparsed)
                expect(serialized == reserialized, "Expected bundled \(starter.fileName) serialize(parse(x)) to be stable")
            } catch {
                fail("Bundled \(starter.fileName) round-trip threw: \(error)")
            }
        }

        TalkieConsole.info("  ✓ bundled starters round-trip")
    }

    private static func testBundledProductizeMemoStarter() {
        guard let definition = SkillStarterLoader.loadBundledStarters()["morning-product-lens"]?.definition else {
            fail("Expected bundled Productize Memo starter")
            return
        }

        expect(definition.name == "Productize Memo", "Expected Productize Memo workflow name")
        expect(definition.maintainer == "talkie", "Expected Talkie-maintained Productize Memo workflow")
        expect(definition.steps.map(\.type) == [.transcribe, .llm, .createNote], "Expected transcribe → Product Lens → source-linked note")

        guard let finalStep = definition.steps.last,
              case .createNote(let config) = finalStep.config
        else {
            fail("Expected Productize Memo to finish with a first-class note")
            return
        }

        expect(config.title == "Product Lens — {{DATE}}", "Expected Product Lens note title")
        expect(config.content == "{{PREVIOUS_OUTPUT}}", "Expected LLM output to become note content")
        expect(config.openAfterCreate, "Expected created Product Lens note to open for editing")

        let createdNoteID = UUID()
        expect(
            WorkflowExecutor.createdNoteIDToOpen(
                in: definition,
                outputs: [finalStep.outputKey: createdNoteID.uuidString]
            ) == createdNoteID,
            "Expected post-run navigation to resolve the created Product Lens note"
        )
        TalkieConsole.info("  ✓ bundled Productize Memo starter parses")
    }

    private static func testLibraryNoteUsesFirstClassCreateStep() {
        let markdown = """
        ---
        name: Product Lens
        ---

        DO library.note
              ↳ title: Morning Product Lens
              ↳ open: true
        """

        do {
            let definition = try parseSkillFile(markdown)
            guard definition.steps.count == 1,
                  case .createNote(let config) = definition.steps[0].config
            else {
                fail("Expected library.note to create a first-class Talkie note")
                return
            }
            expect(config.title == "Morning Product Lens", "Expected library note title")
            expect(config.openAfterCreate, "Expected library note to open after creation")
            expect(serializeSkill(definition).contains("DO library.note"), "Expected library.note serialization")
        } catch {
            fail("Library note parsing threw: \(error)")
        }
    }

    private static func testSaveFileRemainsAFileStep() {
        let markdown = """
        ---
        name: File Export
        ---

        DO saveFile
              ↳ filename: export.md
              ↳ content: {{PREVIOUS_OUTPUT}}
        """

        do {
            let definition = try parseSkillFile(markdown)
            guard definition.steps.count == 1,
                  case .saveFile(let config) = definition.steps[0].config
            else {
                fail("Expected saveFile to remain a generic file step")
                return
            }
            expect(config.filename == "export.md", "Expected save filename to round-trip")
            expect(serializeSkill(definition).contains("DO saveFile"), "Expected saveFile serialization")
        } catch {
            fail("Save file parsing threw: \(error)")
        }
    }

    private static func testCodeWorkspaceCodableCompatibility() {
        do {
            let legacy = WorkflowDefinition(name: "Legacy", description: "", steps: [])
            let legacyData = try JSONEncoder().encode(legacy)
            let decodedLegacy = try JSONDecoder().decode(WorkflowDefinition.self, from: legacyData)
            expect(decodedLegacy.codeWorkspace == nil, "Expected old TWF to default codeWorkspace to nil")

            let id = UUID()
            let code = WorkflowDefinition(
                id: id,
                name: "Code workflow",
                description: "",
                codeWorkspace: .init(workspaceID: id, entryPoint: "src/main.ts", legacyBehaviorID: "legacy-one")
            )
            let decoded = try JSONDecoder().decode(WorkflowDefinition.self, from: JSONEncoder().encode(code))
            expect(decoded.codeWorkspace == code.codeWorkspace, "Expected codeWorkspace to round-trip losslessly")
            TalkieConsole.info("  ✓ code workspace Codable compatibility")
        } catch {
            fail("Code workspace Codable test threw: \(error)")
        }
    }

    private static func testSimpleCodeWorkflowPreservesDomainFields() {
        let id = UUID()
        let json = """
        {"id":"\(id.uuidString)","name":"External","description":"","inputs":{"acceptedRecordTypes":["memo"],"requiredAssets":["transcript"],"surfaces":["manual"],"parameters":[]},"codeWorkspace":{"workspaceID":"\(id.uuidString)","entryPoint":"source.ts"},"steps":[],"isEnabled":false,"isPinned":true,"autoRun":true,"autoRunOrder":4,"source":{"type":"user"}}
        """
        do {
            let workflow = try SimpleWorkflowLoader.load(from: Data(json.utf8))
            expect(workflow.id == id && workflow.codeWorkspace?.workspaceID == id, "Expected stable external workflow identity")
            expect(!workflow.isEnabled && workflow.isPinned && workflow.autoRun && workflow.autoRunOrder == 4, "Expected external preference defaults to survive conversion")
            TalkieConsole.info("  ✓ simple code workflow preserves domain fields")
        } catch {
            fail("Simple code workflow test threw: \(error)")
        }
    }

    private static func testFlatFileIdentityIsStableAcrossReloads() {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "talkie-flat-workflow-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fileURL = directory.appending(path: "stable.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let json = """
        {"name":"Stable flat workflow","description":"","steps":[{"type":"clipboard","content":"{{TRANSCRIPT}}"}]}
        """
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(json.utf8).write(to: fileURL)
            let first = try SimpleWorkflowLoader.load(from: fileURL)
            let second = try SimpleWorkflowLoader.load(from: fileURL)
            expect(first.id == second.id, "Expected omitted flat workflow ID to be stable for its file")
            expect(first.steps.map(\.id) == second.steps.map(\.id), "Expected omitted flat step IDs to be stable for their file")
            expect(first.createdAt == second.createdAt && first.modifiedAt == second.modifiedAt, "Expected omitted flat dates to be stable for their file")
            try Data(json.replacing("Stable flat workflow", with: "Edited flat workflow").utf8).write(to: fileURL, options: .atomic)
            let edited = try SimpleWorkflowLoader.load(from: fileURL)
            expect(edited.id == first.id && edited.steps.map(\.id) == first.steps.map(\.id), "Expected file edits to preserve flat workflow and step identity")
            TalkieConsole.info("  ✓ flat workflow identity is stable across reloads")
        } catch {
            fail("Flat workflow identity test threw: \(error)")
        }
    }

    private static func testEditorAdoptionLedgerRoundTrip() {
        let root = FileManager.default.temporaryDirectory.appending(path: "talkie-adoption-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            let store = WorkflowLegacyAdoptionStore(appSupportDirectory: root)
            let workflowID = UUID()
            var ledger = WorkflowLegacyAdoptionStore.Ledger()
            ledger.receipts["old"] = .init(legacyBehaviorID: "old", workflowID: workflowID, state: .adopted, adoptedAt: Date(), deletedAt: nil)
            try store.save(ledger)
            let adopted = try store.load()
            expect(adopted.receipts["old"]?.workflowID == workflowID, "Expected adoption receipt to survive ISO-8601 save/load")
            store.markDeleted(workflowID: workflowID)
            let tombstoned = try store.load()
            expect(tombstoned.receipts["old"]?.state == .deleted, "Expected deletion tombstone to survive reload")
            TalkieConsole.info("  ✓ editor adoption ledger round-trip")
        } catch {
            fail("Editor adoption ledger test threw: \(error)")
        }
    }

    private static func testMalformedEditorAdoptionLedgerFailsClosed() {
        let root = FileManager.default.temporaryDirectory.appending(path: "talkie-adoption-corrupt-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            let store = WorkflowLegacyAdoptionStore(appSupportDirectory: root)
            try FileManager.default.createDirectory(at: store.ledgerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("not-json".utf8).write(to: store.ledgerURL)
            do {
                _ = try store.load()
                fail("Expected malformed adoption ledger to fail closed")
            } catch {
                store.markDeleted(workflowID: UUID())
                let retainedLedger = try Data(contentsOf: store.ledgerURL)
                expect(String(data: retainedLedger, encoding: .utf8) == "not-json", "Expected malformed ledger to remain untouched")
            }
            TalkieConsole.info("  ✓ malformed editor adoption ledger fails closed")
        } catch {
            fail("Malformed adoption ledger test threw: \(error)")
        }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) {
        TalkieConsole.info("  ❌ \(message)")
        assertionFailure(message)
    }
}
