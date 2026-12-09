import AVFoundation
import Foundation
import GRDB
import Testing
@testable import TalkieKit

@Suite("Meeting user notes")
struct MeetingUserNoteTests {
    @Test("A saved note survives restart and a retry retains its original position")
    func restartAndRetry() throws {
        let scratch = MeetingScratch()
        let store = MeetingManifestStore(layout: scratch.layout)
        let journal = MeetingSegmentJournal(store: store,
                                           manifest: makeMeetingTestManifest(sessionID: scratch.sessionID))
        let text = "  Follow up with Sam.\nKeep the first version small. 📝  "
        let note = try journal.addUserNote(text: text, atHostSeconds: 142.25)
        let loaded = try #require(try store.load())
        #expect(loaded.userNotes == [note])
        #expect(note.text == text)
        #expect(note.offsetSeconds == 42.25)
        let restarted = MeetingSegmentJournal(store: store, manifest: loaded)
        #expect(try restarted.addUserNote(id: note.id, text: text, atHostSeconds: 180) == note)
        #expect(throws: MeetingUserNote.ValidationError.self) {
            try restarted.addUserNote(id: note.id, text: "different", atHostSeconds: 181)
        }
        #expect(try store.load()?.userNotes?.count == 1)
    }

    @Test("Invalid text, invalid times, paused and ended sessions reject new notes")
    func validation() throws {
        let scratch = MeetingScratch()
        let journal = MeetingSegmentJournal(layout: scratch.layout,
                                           manifest: makeMeetingTestManifest(sessionID: scratch.sessionID))
        for time in [-1.0, Double.infinity, Double.nan] {
            #expect(throws: MeetingUserNote.ValidationError.self) {
                try journal.addUserNote(text: "Note", atHostSeconds: time)
            }
        }
        #expect(throws: MeetingUserNote.ValidationError.self) {
            try journal.addUserNote(text: " \n\t ", atHostSeconds: 101)
        }
        for state in [MeetingSessionState.paused, .finalizing, .finalized, .discarded] {
            try journal.update { $0.state = state }
            #expect(throws: MeetingUserNote.ValidationError.self) {
                try journal.addUserNote(text: "Note", atHostSeconds: 102)
            }
        }
        #expect(journal.manifest.userNotes == nil)
    }

    @Test("A failed disk save throws and does not acknowledge an in-memory-only note")
    func failedSave() throws {
        let scratch = MeetingScratch()
        let obstruction = scratch.root.appending(path: "not-a-directory")
        try Data([1]).write(to: obstruction)
        let journal = MeetingSegmentJournal(
            store: MeetingManifestStore(manifestURL: obstruction.appending(path: "manifest.json")),
            manifest: makeMeetingTestManifest(sessionID: scratch.sessionID))
        #expect(throws: (any Error).self) {
            try journal.addUserNote(text: "Must reach disk", atHostSeconds: 101)
        }
        #expect(journal.manifest.userNotes == nil)
    }

    @Test("Concurrent audio events and note writes retain every acknowledged mutation")
    func concurrentJournalWrites() async throws {
        let scratch = MeetingScratch()
        let journal = MeetingSegmentJournal(layout: scratch.layout,
                                           manifest: makeMeetingTestManifest(sessionID: scratch.sessionID))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<24 {
                group.addTask {
                    try journal.addUserNote(text: "Note \(index)", atHostSeconds: 100 + Double(index))
                }
                group.addTask {
                    journal.recordEvent(MeetingFeedEvent(kind: .tapRebound, feed: .remoteMix,
                                                         atHostSeconds: 100 + Double(index), detail: "synthetic"))
                }
            }
            try await group.waitForAll()
        }
        let loaded = try #require(try MeetingManifestStore(layout: scratch.layout).load())
        #expect(loaded.userNotes?.count == 24)
        #expect(loaded.events.count == 24)
        #expect(loaded.userNotes == journal.manifest.userNotes)
        #expect(loaded.events == journal.manifest.events)
    }

    @Test("Legacy manifests and objects decode; a damaged note does not orphan audio")
    func legacyAndDamagedNotes() throws {
        let manifest = makeMeetingTestManifest(sessionID: UUID(), state: .finalized)
        let data = try MeetingManifestStore.encoder.encode(manifest)
        #expect(try MeetingManifestStore.decoder.decode(MeetingManifest.self, from: data).userNotes == nil)
        #expect(try MeetingCapturedObject.make(from: manifest).assets == nil)
        #expect(TalkieObjectAssets.from(json: "{}")?.meetingUserNotes == nil)
        let valid = try MeetingUserNote(text: "Keep this", offsetSeconds: 1)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let noteJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(valid))
        json["userNotes"] = [noteJSON, ["id": UUID().uuidString, "text": "bad", "offsetSeconds": -1]]
        let repaired = try MeetingManifestStore.decodeTolerantly(
            JSONSerialization.data(withJSONObject: json), sourceURL: URL(filePath: "manifest.json"))
        #expect(repaired.manifest.userNotes == [valid])
        #expect(repaired.repairs.contains("dropped 1 unreadable userNotes entries"))
    }

    @Test("Ingest backfills once, preserves unrelated data and checks meeting identity")
    func ingestBackfill() throws {
        var manifest = makeMeetingTestManifest(sessionID: UUID(), state: .finalized)
        manifest.userNotes = [try MeetingUserNote(text: "A user note", offsetSeconds: 1)]
        var object = TalkieObject(id: manifest.sessionID, type: .meeting, notes: "Scratchpad")
        object.assetsJSON = TalkieObjectAssets(meetingDigestJSON: "generated digest").toJSON()
        #expect(try MeetingCapturedObject.copyUserNotes(from: manifest, to: &object))
        let firstJSON = object.assetsJSON
        #expect(try !MeetingCapturedObject.copyUserNotes(from: manifest, to: &object))
        #expect(object.assetsJSON == firstJSON)
        #expect(object.notes == "Scratchpad")
        #expect(object.assets?.meetingDigestJSON == "generated digest")
        #expect(object.assets?.meetingNotesRuns == nil)
        #expect(object.assets?.isEmpty == false)
        manifest.sessionID = UUID()
        #expect(throws: MeetingCapturedObject.IngestError.self) {
            try MeetingCapturedObject.copyUserNotes(from: manifest, to: &object)
        }
        manifest.state = .recording
        #expect(throws: MeetingCapturedObject.IngestError.self) { try MeetingCapturedObject.make(from: manifest) }
    }

    @Test("Recorder note command and legacy status messages round trip")
    func wireCompatibility() throws {
        let request = MeetingRecorderRequest(cmd: .addUserNote, noteID: UUID(), noteText: "A note")
        let decoded = try MeetingRecorderWire.decoder.decode(
            MeetingRecorderRequest.self, from: MeetingRecorderWire.encoder.encode(request))
        #expect(decoded.noteID == request.noteID)
        #expect(decoded.noteText == request.noteText)
        let legacy = try MeetingRecorderWire.decoder.decode(MeetingRecorderRequest.self,
                                                             from: Data(#"{"cmd":"status"}"#.utf8))
        #expect(legacy.noteID == nil)
        let response = try MeetingRecorderWire.decoder.decode(MeetingRecorderResponse.self,
                                                              from: Data(#"{"ok":true}"#.utf8))
        #expect(response.userNote == nil)
    }

    @Test("Finished synthetic meeting retains the pause in playback and notes through SQLite")
    func finishedFixture() throws {
        let fixture = try MeetingUserNoteFixture()
        defer { fixture.cleanUp() }
        let (object, manifest) = try fixture.finish()
        #expect(object.id == manifest.sessionID)
        #expect(object.assets?.meetingUserNotes == manifest.userNotes)
        #expect(object.assets?.meetingUserNotes?.map(\.offsetSeconds) == [38, 126, 262, 413])
        #expect(manifest.pauses == [MeetingPauseRange(start: 180, end: 210)])
        #expect(object.duration == 450) // Existing object convention: committed capture duration.

        let file = try AVAudioFile(forReading: fixture.playbackURL)
        #expect(abs(Double(file.length) / file.processingFormat.sampleRate - 480) < 0.1)
        // Known tone before/after pause, silence inside: finalized playback
        // keeps the 30-second gap. The post-resume note stays at 4:22, not 3:52.
        #expect(try rms(file, at: 170) > 0.01)
        #expect(try rms(file, at: 195) < 0.001)
        #expect(try rms(file, at: 262) > 0.01)

        if let path = ProcessInfo.processInfo.environment["TALKIE_MEETING_NOTE_FIXTURE_OUTPUT"] {
            let output = URL(filePath: path, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(object).write(to: output.appending(path: "meeting.json"), options: .atomic)
            var exported = manifest
            // Only this runtime bookkeeping date is normalized for deterministic exports.
            exported.updatedAt = manifest.createdAt.addingTimeInterval(480)
            try encoder.encode(exported).write(to: output.appending(path: "manifest.json"), options: .atomic)
        }
    }

    private func rms(_ file: AVAudioFile, at seconds: Double) throws -> Double {
        file.framePosition = AVAudioFramePosition(seconds * file.processingFormat.sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1_600))
        try file.read(into: buffer)
        let samples = try #require(buffer.floatChannelData?[0])
        let count = Int(buffer.frameLength)
        return sqrt((0..<count).reduce(0.0) { $0 + Double(samples[$1] * samples[$1]) } / Double(count))
    }
}

/// Uses the production journal, finalizer, baseline builder and GRDB record.
/// No capture sources, permissions, providers, or user's database are involved.
private final class MeetingUserNoteFixture {
    let scratch: MeetingScratch
    let playbackURL: URL
    let journal: MeetingSegmentJournal

    init() throws {
        let id = try #require(UUID(uuidString: "A1000000-0000-4000-8000-000000000001"))
        scratch = MeetingScratch(sessionID: id)
        playbackURL = scratch.root.appending(path: "Audio/\(id.uuidString).m4a")
        var manifest = makeMeetingTestManifest(sessionID: id, feeds: [.localMic])
        manifest.createdAt = Date(timeIntervalSince1970: 1_788_537_600)
        manifest.title = "Release planning (synthetic)"
        manifest.epochHostSeconds = 1_000
        journal = MeetingSegmentJournal(layout: scratch.layout, manifest: manifest)
        try journal.save()
    }

    func cleanUp() { try? FileManager.default.removeItem(at: scratch.root) }

    func finish() throws -> (TalkieObject, MeetingManifest) {
        try addNote(1, at: 38, text: "Keep the first release focused on capture and finding things later.")
        try addNote(2, at: 126, text: "Sam will bring two onboarding examples on Friday.")
        try writeSegment(index: 0, start: 0, duration: 180)
        try journal.update {
            $0.state = .paused
            $0.pauses = [MeetingPauseRange(start: 180)]
        }
        try journal.update {
            $0.pauses[0].end = 210
            $0.state = .recording
        }
        // Simulate recorder restart; read notes and clock epoch from disk.
        let loaded = try #require(try MeetingManifestStore(layout: scratch.layout).load())
        let restarted = MeetingSegmentJournal(layout: scratch.layout, manifest: loaded)
        try addNote(3, at: 262, text: "Open question: should notes sit beside the transcript or above it?", journal: restarted)
        try addNote(4, at: 413, text: "Try the saved meeting first.\nAdjust the presentation after we can see it.", journal: restarted)
        try writeSegment(index: 1, start: 210, duration: 270, journal: restarted)
        try restarted.update { $0.state = .finalizing }
        try MeetingFinalizer().finalize(manifest: restarted.manifest,
                                         layout: scratch.layout, playbackURL: playbackURL)
        try restarted.update {
            $0.state = .finalized
            $0.captureOutcome = .completed
            $0.recovered = false
        }
        let finalized = try #require(try MeetingManifestStore(layout: scratch.layout).load())
        let object = try MeetingCapturedObject.make(from: finalized)
        let database = try DatabaseQueue(path: scratch.root.appending(path: "fixture.sqlite").path)
        let saved = try database.write { db in
            try db.create(table: "recordings") { table in
                table.column("id", .text).primaryKey()
                for key in ["type", "text", "title", "notes", "audioFilename", "source", "sourceDeviceId",
                            "transcriptionStatus", "transcriptionError", "transcriptionModel", "summary",
                            "tasks", "reminders", "pendingWorkflowIds", "metadataJSON", "assetsJSON", "parentId"] {
                    table.column(key, .text)
                }
                table.column("duration", .double)
                table.column("segmentIndex", .integer)
                for key in ["createdAt", "lastModified", "deletedAt", "pinnedAt", "starredAt", "promotedAt", "cloudSyncedAt"] {
                    table.column(key, .datetime)
                }
                for key in ["isProcessingSummary", "isProcessingTasks", "isProcessingReminders", "autoProcessed"] {
                    table.column(key, .boolean)
                }
            }
            try object.insert(db)
            return try #require(try TalkieObject.fetchOne(db, key: object.id))
        }
        return (saved, finalized)
    }

    private func addNote(_ index: Int, at offset: Double, text: String,
                         journal target: MeetingSegmentJournal? = nil) throws {
        let id = try #require(UUID(uuidString: "B1000000-0000-4000-8000-00000000000\(index)"))
        try (target ?? journal).addUserNote(id: id, text: text, atHostSeconds: 1_000 + offset)
    }

    private func writeSegment(index: Int, start: Double, duration: Int,
                              journal target: MeetingSegmentJournal? = nil) throws {
        let sink = target ?? journal
        let url = scratch.layout.segmentURL(feed: .localMic, index: index)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try MeetingWAVWriter(url: url)
        // A quiet, deterministic test tone; never microphone input.
        let second = (0..<16_000).map { Int16(1_000 * sin(2 * Double.pi * 440 * Double($0) / 16_000)) }
        for _ in 0..<duration { try writer.append(second) }
        try writer.finishWriting()
        try writer.sync()
        writer.close()
        sink.upsertClockRun(MeetingClockRun(
            id: index + 1, feed: .localMic, deviceName: "Synthetic test tone", deviceUID: nil,
            sampleRate: 16_000, channelCount: 1,
            firstHostSeconds: 1_000 + start, firstSampleTime: 0,
            lastHostSeconds: 1_000 + start + Double(duration), lastSampleTime: Double(duration * 16_000)))
        sink.commitSegment(MeetingCommittedSegment(
            feed: .localMic, index: index, filename: url.lastPathComponent,
            frameCount: duration * 16_000, byteCount: duration * 32_000 + 44, clockRunID: index + 1,
            firstHostSeconds: 1_000 + start, lastHostSeconds: 1_000 + start + Double(duration)))
    }
}
