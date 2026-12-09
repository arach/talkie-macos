//
//  SelectionOCRFlow.swift
//  TalkieAgent
//
//  Orchestrates the OCR fallback tier for selection capture:
//  region picker → screen capture → Vision OCR.
//
//  Confirmation is deliberately not here. It used to be a titled NSPanel with a
//  TextEditor, which cannot work from this process: the agent is a background
//  accessory app, so `makeKey()` on a non-activating panel never takes keyboard
//  focus — the field could not be typed into and Return/Escape never fired. The
//  readout HUD owns confirmation now, on the same non-activating panel as the
//  source picker, reading keys through the CGEvent tap that surface already uses.
//

import AppKit
import TalkieKit

private let log = Log(.system)

@MainActor
final class SelectionOCRFlow {
    static let shared = SelectionOCRFlow()
    private init() {}

    private var inFlight = false

    /// Region pick → capture → OCR. Each failure is named rather than collapsed
    /// into nil, because the caller has to tell the user which step gave up.
    func capture() async -> ReadoutResolution {
        guard !inFlight else {
            log.debug("SelectionOCRFlow: already in flight, skipping")
            return .cancelled
        }
        inFlight = true
        defer { inFlight = false }

        // 1. Region pick
        let picker = RegionPickerOverlay()
        guard let rect = await picker.pickRegion() else {
            log.debug("SelectionOCRFlow: region pick cancelled")
            return .cancelled
        }

        // 2. Pixel grab. The usual cause of a nil here is Screen Recording not
        // being granted to *this* process — the agent has its own TCC identity,
        // separate from Talkie.app's.
        guard let image = await VisionOCRService.shared.captureScreenRegion(rect) else {
            log.error("SelectionOCRFlow: screen capture returned nil for \(String(describing: rect))")
            return .failed("Couldn't capture that area. Check Screen Recording for Talkie Agent.")
        }

        // 3. OCR
        let ocrText: String
        do {
            ocrText = try await VisionOCRService.shared.recognizeText(in: image)
        } catch {
            log.error("SelectionOCRFlow: OCR failed: \(error.localizedDescription)")
            return .failed("Couldn't read that area.")
        }

        let trimmed = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            log.info("SelectionOCRFlow: region contained no recognizable text")
            return .failed("No text found in that area.")
        }

        log.info("SelectionOCRFlow: recognized \(trimmed.count) chars from region")
        return .resolved(ReadoutResolvedText(text: trimmed, kind: .ocrRegion))
    }
}
