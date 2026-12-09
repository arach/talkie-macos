#!/usr/bin/env python3
"""Synthetic private Vox wire fixture. Never accesses user models or audio."""
import base64
import io
import wave
import hashlib
import json
import os
import socket
import struct
import sys
import time

path, token = sys.argv[1:]
os.umask(0o077)
server = socket.socket(socket.AF_UNIX)
server.bind(path)
# Reproduce the bind-before-private-mode startup race deterministically in tests.
time.sleep(float(os.environ.get("TALKIE_FIXTURE_BIND_DELAY_SECONDS", "0")))
os.chmod(path, 0o600)
server.listen(4)
# Existence of the socket alone is not readiness: bind precedes chmod/listen.
ready = os.open(path + ".ready", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
os.close(ready)


def read_exact(connection, size):
    data = b""
    while len(data) < size:
        part = connection.recv(size - len(data))
        if not part:
            raise EOFError
        data += part
    return data


def frame(connection, payload, opcode=1):
    if not isinstance(payload, bytes):
        payload = json.dumps(payload).encode()
    size = len(payload)
    header = bytes([0x80 | opcode])
    if size < 126:
        header += bytes([size])
    elif size <= 65535:
        header += b"\x7e" + struct.pack("!H", size)
    else:
        header += b"\x7f" + struct.pack("!Q", size)
    connection.sendall(header + payload)


while True:
    connection, _ = server.accept()
    try:
        header = b""
        while not header.endswith(b"\r\n\r\n"):
            header += read_exact(connection, 1)
            if len(header) > 8192:
                raise ValueError("oversized header")
        fields = {}
        for line in header.decode().split("\r\n")[1:]:
            if line:
                key, value = line.split(":", 1)
                fields[key.lower()] = value.strip()
        if fields.get("x-lattices-token") != token:
            connection.sendall(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
            continue
        accept = base64.b64encode(hashlib.sha1((fields["sec-websocket-key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest())
        connection.sendall(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept + b"\r\n\r\n")
        sequence = 0
        text = ""
        activity_fixture = False
        while True:
            a, b = read_exact(connection, 2)
            size = b & 127
            if size == 126:
                size = struct.unpack("!H", read_exact(connection, 2))[0]
            elif size == 127:
                size = struct.unpack("!Q", read_exact(connection, 8))[0]
            mask = read_exact(connection, 4) if b & 128 else b"\0" * 4
            payload = bytes(v ^ mask[i % 4] for i, v in enumerate(read_exact(connection, size)))
            if a & 15 == 10:
                continue
            request = json.loads(payload)
            call_id = request["id"]
            method = request["method"]
            if method == "models.preload":
                model = request["params"].get("modelId", "")
                if model == "synthetic-hold-preload": time.sleep(2)
                if model == "synthetic-fail-preload":
                    time.sleep(.1)
                    frame(connection, {"id": call_id, "error": "synthetic preparation failed"}); continue
                frame(connection, {"id": call_id, "event": "models.progress", "data": {"progress": 1}})
                frame(connection, {"id": call_id, "result": {"model": {}}})
            elif method == "annotate.file":
                params = request["params"]
                eleven = params.get("modelId") == "elevenlabs:scribe_v2"
                name = "ELEVENLABS_API_KEY" if eleven else "DEEPGRAM_API_KEY"
                key = params.get("credentials", {}).get(name)
                path = params.get("path", "")
                if key == "reflect-annotation-key":
                    frame(connection, {"id": call_id, "error": "echoed " + key}); continue
                if key not in ["fixture-key-a", "fixture-key-b"]:
                    frame(connection, {"id": call_id, "error": "annotation_credentials_required"}); continue
                if "status-" in path:
                    status = path.split("status-")[-1].split(".")[0]
                    frame(connection, {"id": call_id, "error": "annotation_http_error: HTTP " + status}); continue
                if (not eleven and (params.get("tagAudioEvents") or "numSpeakers" in params)) or "text" in params or "words" in params:
                    frame(connection, {"id": call_id, "error": "unsupported fixture options"}); continue
                if "options" in path and (not params.get("diarize") or params.get("languageCode") != "eng" or params.get("numSpeakers") != 2 or not params.get("tagAudioEvents")):
                    frame(connection, {"id": call_id, "error": "fixture option forwarding mismatch"}); continue
                if "hold-annotation" in path: time.sleep(2)
                speaker = ("speaker_0" if eleven else "0") if params.get("diarize") else None
                word = {"word": "Hello", "start": 0.1, "end": 0.5, "speakerId": speaker,
                        "confidence": None if eleven else 0.91, "logProbability": -0.1 if eleven else None,
                        "speakerConfidence": None if eleven else 0.8, "language": None if eleven else "es"}
                if "invalid-timing" in path: word["start"] = -1
                if "missing-timing" in path: del word["start"]
                event = {"label": "(laughter)", "start": 0.7, "end": 0.9, "speakerId": speaker, "logProbability": -0.2}
                account = "a" if key == "fixture-key-a" else "b"
                result = {"modelId": params["modelId"], "providerId": "elevenlabs" if eleven else "deepgram",
                          "providerRequestId": None if "missing-id" in path else "request-" + account,
                          "words": [word], "audioEvents": [event] if eleven and params.get("tagAudioEvents") else [],
                          "duration": 1.2, "durationSource": "media-file", "language": "eng" if eleven else None,
                          "languages": ["eng"] if eleven else ["en", "es"], "unavailableFields": ["providerModelIds"],
                          "unsupportedFields": ["words.confidence"] if eleven else ["audioEvents"]}
                if "wrong-model" in path: result["modelId"] = "unselected-model"
                frame(connection, {"id": call_id, "result": result})
            elif method == "synthesize.voices":
                params = request["params"]
                key = params.get("credentials", {}).get("ELEVENLABS_API_KEY")
                if params["modelId"] == "avspeech:system":
                    assert params.get("credentials") == {}
                    if params["clientId"] == "catalog-wire":
                        voices = [
                            {"id": "premium-name-is-not-evidence", "name": "Premium", "available": True, "isDefault": True, "quality": None},
                            {"id": "plain-id", "name": "Enhanced evidence", "language": "en-US", "available": True, "isDefault": False, "quality": "enhanced"},
                            {"id": "future", "name": "Future", "available": True, "quality": "future-quality"}
                        ]
                    else:
                        assert params["clientId"] == "talkie-black-channel-test"
                        voices = [{"id": "synthetic-system-en", "name": "Synthetic system voice", "language": "en-US", "available": True}]
                    frame(connection, {"id": call_id, "result": {"voices": voices}})
                elif params["modelId"] == "reflect-voice-error":
                    frame(connection, {"id": call_id, "error": "vendor echoed " + (key or "")})
                else:
                    account = {"fixture-key-a": "a", "fixture-key-b": "b"}.get(key)
                    frame(connection, {"id": call_id, "result": {"voices": [{"id": "voice-" + account if account else "unconfigured", "name": "Synthetic voice", "available": account is not None}]}})
            elif method == "synthesize.generate":
                params = request["params"]
                key = params.get("credentials", {}).get("ELEVENLABS_API_KEY")
                if params["modelId"] == "avspeech:system":
                    assert params.get("credentials") == {} and params["format"] == "wav"
                    if params["clientId"] == "system-default-selection":
                        assert params["text"] == "synthetic default fixture" and params.get("voiceId") is None
                    else:
                        assert params["clientId"] == "talkie-black-channel-test"
                        assert params["text"] == "synthetic diagnostic fixture"
                        assert params["voiceId"] == "synthetic-system-en" and params["speed"] == 1
                    output = io.BytesIO()
                    with wave.open(output, "wb") as wav:
                        wav.setnchannels(1); wav.setsampwidth(2); wav.setframerate(16000)
                        wav.writeframes(b"\0\0" * 160)
                    frame(connection, {"id": call_id, "result": {"format": "wav", "audioBase64": base64.b64encode(output.getvalue()).decode()}})
                elif params["modelId"] == "reflect-error":
                    frame(connection, {"id": call_id, "error": "vendor echoed " + (key or "") + " " + params["text"]})
                elif key not in ["fixture-key-a", "fixture-key-b"]:
                    frame(connection, {"id": call_id, "error": "missing fixture key"})
                elif params["modelId"] == "invalid-wave":
                    frame(connection, {"id": call_id, "result": {"format": "wav", "audioBase64": base64.b64encode(b"not a WAV payload" * 4).decode()}})
                else:
                    if params["text"] == "hold-tts": time.sleep(2)
                    output = io.BytesIO()
                    with wave.open(output, "wb") as wav:
                        wav.setnchannels(1); wav.setsampwidth(2); wav.setframerate(16000)
                        wav.writeframes(b"\0\0" * 160)
                    frame(connection, {"id": call_id, "result": {"format": "wav", "audioBase64": base64.b64encode(output.getvalue()).decode()}})
            elif method == "transcribe.stream.start":
                activity_fixture = request["params"].get("modelId") == "synthetic-activity"
                frame(connection, {"id": call_id, "result": {"sessionId": "synthetic", "sampleRate": 16000, "channels": 1, "encoding": "float32le", "maxPacketSamples": 16000, "nextSequence": 0}})
            elif method == "transcribe.stream.append":
                params = request["params"]
                audio = base64.b64decode(params["audioBase64"])
                if params["sequence"] != sequence or not 0 < len(audio) <= 64000:
                    frame(connection, {"id": call_id, "error": "sequence or packet violation"})
                    continue
                sequence += 1
                text = "delayed decoder" if activity_fixture else "preview " + str(sequence)
                update = {"text": text, "words": [], "endOfUtterance": False, "processedAudioMs": sequence * 560, "chunkLatencyMs": 1}
                if activity_fixture:
                    # A decoder endpoint on packet 3 is deliberately unrelated
                    # to RMS onset/silence. Packets 1/2 have no decoder result.
                    update["endOfUtterance"] = True
                    updates = [update] if sequence == 3 else []
                else:
                    updates = [update]
                frame(connection, {"id": call_id, "result": {"sessionId": "synthetic", "nextSequence": sequence, "updates": updates}})
            elif method == "transcribe.stream.finish":
                update = {"text": text + " final tail", "words": [], "endOfUtterance": True, "endpointSource": "model", "processedAudioMs": sequence * 560, "chunkLatencyMs": 1}
                frame(connection, {"id": call_id, "result": {"sessionId": "synthetic", "result": update}})
            elif method == "transcribe.stream.cancel":
                frame(connection, {"id": call_id, "result": {"cancelled": True}})
            elif method == "test.hold":
                time.sleep(2)
            elif method == "test.disconnect":
                break
            elif method == "test.error":
                frame(connection, {"id": call_id, "error": "synthetic error"})
            elif method == "test.wrongID":
                frame(connection, {"id": "wrong", "result": {}})
            elif method == "test.progress":
                frame(connection, b"ping", opcode=9)
                frame(connection, {"id": call_id, "event": "models.progress", "data": {"progress": 0.5}})
                frame(connection, {"id": call_id, "result": {"text": "x" * 70000}})
            else:
                frame(connection, {"id": call_id, "result": {"method": method, "params": request["params"]}})
    except (EOFError, BrokenPipeError, ConnectionResetError):
        pass
    finally:
        connection.close()
