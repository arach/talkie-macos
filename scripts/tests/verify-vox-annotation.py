#!/usr/bin/env python3
"""Production Talkie meeting adapter -> real private voxd -> loopback vendor fixtures.
No paid calls, installed app changes, microphone, or ASR model loads.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import secrets
import select
import socket
import stat
import subprocess
import threading
import time
import urllib.parse
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PATHS = {'scribe': '/scribe', 'deepgram': '/listen', 'state': '/__fixture/state'}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--daemon', type=Path, required=True)
    parser.add_argument('--probe', type=Path, required=True)
    parser.add_argument('--output-root', type=Path, default=Path.home() / 'Library/Caches/codex-builds/talkie-vox-annotation-validation')
    args = parser.parse_args()
    for executable in [args.daemon, args.probe]:
        if not executable.is_file() or not os.access(executable, os.X_OK):
            parser.error(f'Build executable first: {executable}')
    root = args.output_root.expanduser().absolute()
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = root.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        parser.error('Output root must be private, same-user and not a symlink.')
    sock = root / 'v.sock'
    if sock.exists() or sock.is_symlink():
        parser.error('Refusing an existing private socket.')
    output = root / time.strftime('run-%Y%m%dT%H%M%SZ', time.gmtime())
    output.mkdir(mode=0o700)
    home = output / 'vox-home'
    home.mkdir(mode=0o700)
    audio = output / 'synthetic.wav'
    with wave.open(str(audio), 'wb') as wav:
        wav.setparams((1, 2, 16000, 0, 'NONE', 'not compressed'))
        wav.writeframes(bytes(64000))
    audio_bytes = audio.read_bytes()
    first, second, invalid, slow = ['fixture-' + secrets.token_hex(24) for _ in range(4)]
    accounts = {first: 'a', second: 'b', slow: 'slow'}
    lock = threading.Lock()
    state = {'slowStarted': False, 'slowPeerClosed': False}
    events, failures = [], []

    class Vendor(BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.1'
        def log_message(self, *_): pass
        def reply(self, code, data):
            self.send_response(code)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(data)))
            self.end_headers(); self.wfile.write(data); self.wfile.flush()
        def do_GET(self):
            if self.path != PATHS['state']: self.reply(404, b'{}'); return
            with lock: data = json.dumps(state).encode()
            self.reply(200, data)
        def do_POST(self):
            try:
                length = int(self.headers.get('Content-Length', '0'))
                assert 0 < length < 100000, 'unexpected upload size'
                body = self.rfile.read(length)
                url = urllib.parse.urlsplit(self.path)
                eleven = url.path == PATHS['scribe']
                assert eleven or url.path == PATHS['deepgram'], 'unknown annotation route'
                key = self.headers.get('xi-api-key') if eleven else self.headers.get('Authorization', '').removeprefix('Token ')
                account = accounts.get(key)
                with lock: events.append({'provider': 'elevenlabs' if eleven else 'deepgram', 'account': account or 'rejected'})
                assert self.headers.get('Cache-Control') == 'no-store', 'upload cache fence missing'
                if not account:
                    self.reply(401, json.dumps({'detail': key}).encode()); return
                if eleven:
                    for field, value in [('model_id', 'scribe_v2'), ('diarize', 'true'), ('timestamps_granularity', 'word'), ('tag_audio_events', 'true'), ('webhook', 'false')]:
                        assert f'name="{field}"\r\n\r\n{value}'.encode() in body, 'Scribe option mismatch'
                    assert audio_bytes in body and key.encode() not in body, 'Scribe upload mismatch'
                    if account != 'slow':
                        assert b'name="language_code"\r\n\r\neng' in body and b'name="num_speakers"\r\n\r\n2' in body, 'Scribe hints missing'
                else:
                    query = urllib.parse.parse_qs(url.query)
                    assert query['model'] == ['nova-3'] and query['detect_language'] == ['true'], 'Deepgram options missing'
                    assert query['utterances'] == ['true'] and body == audio_bytes, 'Deepgram upload mismatch'
                if account == 'slow':
                    with lock: state['slowStarted'] = True
                    deadline = time.monotonic() + 5
                    while time.monotonic() < deadline:
                        ready, _, _ = select.select([self.connection], [], [], .05)
                        if ready:
                            try: closed = not self.connection.recv(1, socket.MSG_PEEK)
                            except OSError: closed = True
                            if closed:
                                with lock: state['slowPeerClosed'] = True
                                return
                    self.reply(504, b'{}'); return
                if eleven:
                    response = {'text': 'Hello [laughter] World', 'transcription_id': 'scribe-' + account, 'language_code': 'eng', 'words': [
                        {'text': 'Hello', 'type': 'word', 'start': 0, 'end': .4, 'speaker_id': 'speaker_2', 'logprob': -.2},
                        {'text': '[laughter]', 'type': 'audio_event', 'start': .5, 'end': .6, 'speaker_id': 'speaker_2'},
                        {'text': 'World', 'type': 'word', 'start': 1, 'end': 1.4, 'speaker_id': 'speaker_7'}]}
                else:
                    response = {'metadata': {'request_id': 'deepgram-' + account, 'duration': 2, 'model_info': {'rev': {'name': 'nova-3'}}},
                        'results': {'channels': [{'alternatives': [{'transcript': 'Hello World', 'languages': ['en'], 'words': [
                            {'word': 'hello', 'punctuated_word': 'Hello', 'start': 0, 'end': .4, 'speaker': 0, 'confidence': .97, 'language': 'en'},
                            {'word': 'world', 'punctuated_word': 'World', 'start': 1, 'end': 1.4, 'speaker': 1}]}]}]}}
                self.reply(200, json.dumps(response).encode())
            except Exception as error:
                with lock: failures.append(type(error).__name__)  # No reflected headers/body.
                self.close_connection = True

    server = ThreadingHTTPServer(('127.0.0.1', 0), Vendor)
    thread = threading.Thread(target=server.serve_forever, daemon=True); thread.start()
    env = {k: v for k, v in os.environ.items() if not k.startswith('VOX_') and not k.endswith('_API_KEY') and not k.startswith('TALKIE_ANNOTATION_KEY_')}
    base = f'http://127.0.0.1:{server.server_port}'
    env.update(VOX_HOME=str(home), VOX_SOCKET_PATH=str(sock), VOX_AUTH_TOKEN=secrets.token_hex(32),
        VOX_ANNOTATION_ELEVENLABS_URL=base + PATHS['scribe'], VOX_ANNOTATION_DEEPGRAM_URL=base + PATHS['deepgram'])
    metadata = {name: hashlib.sha256(path.read_bytes()).hexdigest() for name, path in [('daemonSHA256', args.daemon), ('probeSHA256', args.probe)]}
    metadata.update(scope='production Talkie factory/adapter, real private daemon, synthetic local vendor responses', paidVendorCalls=False, loanKeysInDaemonEnvironment=False)
    daemon = None
    try:
        with (output / 'daemon.log').open('w') as log:
            daemon = subprocess.Popen([str(args.daemon.absolute()), '--private'], env=env, stdout=log, stderr=log)
            metadata['daemonPID'] = daemon.pid
            runtime = home / 'runtime.json'
            deadline = time.monotonic() + 10
            while not runtime.exists() and time.monotonic() < deadline:
                if daemon.poll() is not None: raise RuntimeError('Private annotation daemon exited')
                time.sleep(.05)
            if not runtime.is_file() or stat.S_IMODE(runtime.stat().st_mode) != 0o600:
                raise RuntimeError('Private capability missing or unsafe')
            probe_env = {k: v for k, v in env.items() if k not in ['VOX_SOCKET_PATH', 'VOX_AUTH_TOKEN']}
            probe_env.update(TALKIE_VOX_ANNOTATION_FIXTURE='1', TALKIE_ANNOTATION_DAEMON_PID=str(daemon.pid),
                TALKIE_ANNOTATION_KEY_A=first, TALKIE_ANNOTATION_KEY_B=second, TALKIE_ANNOTATION_KEY_INVALID=invalid, TALKIE_ANNOTATION_KEY_SLOW=slow)
            result = subprocess.run([str(args.probe.absolute()), 'daemon-annotation', str(audio)], env=probe_env, capture_output=True, text=True, timeout=60)
            (output / 'probe.json').write_text(result.stdout); (output / 'probe.stderr').write_text(result.stderr)
            if result.returncode: raise RuntimeError('Talkie annotation probe failed; inspect private evidence')
            deadline = time.monotonic() + 5
            while not state['slowPeerClosed'] and time.monotonic() < deadline: time.sleep(.05)
            with lock: snapshot = dict(state, requests=list(events), fixtureFailures=list(failures))
            (output / 'vendor-summary.json').write_text(json.dumps(snapshot, indent=2) + '\n')
            if failures or not state['slowPeerClosed'] or len(events) != 8:
                raise RuntimeError('Vendor request/cancellation contract failed')
            for path in list(home.rglob('*')) + [output / 'daemon.log', output / 'probe.json', output / 'probe.stderr']:
                if path.is_file() and any(key.encode() in path.read_bytes() for key in [first, second, invalid, slow]):
                    raise RuntimeError('Loaned annotation key persisted in private evidence/store')
            metadata.update(credentialLeakDetected=False, vendorCancellationObserved=True, independentCapabilityDiscovery=True)
    finally:
        if daemon is not None:
            daemon.terminate()
            try: daemon.wait(timeout=15)
            except subprocess.TimeoutExpired: daemon.kill(); daemon.wait()
            metadata['capabilityAndSocketRemoved'] = not (home / 'runtime.json').exists() and not sock.exists()
        with lock: snapshot = dict(state, requests=list(events), fixtureFailures=list(failures))
        (output / 'vendor-summary.json').write_text(json.dumps(snapshot, indent=2) + '\n')
        server.shutdown(); server.server_close(); thread.join(timeout=5)
        (output / 'metadata.json').write_text(json.dumps(metadata, indent=2) + '\n')
    if not metadata['capabilityAndSocketRemoved']: raise RuntimeError('Private capability/socket not removed')
    print(f'Talkie real Vox annotation verification passed; evidence: {output}')


if __name__ == '__main__': main()
