#!/usr/bin/env python3
"""Real Talkie client -> private voxd -> bundled voxttsd, with local vendor fixtures.

No paid API calls, installed app changes, microphone capture or audio playback.
Loaned synthetic account keys exist only in memory/process environments.
"""
import argparse
import hashlib
import io
import json
import math
import os
from pathlib import Path
import secrets
import select
import socket
import signal
import stat
import struct
import subprocess
import threading
import time
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

PATHS = {'voices': '/v2/voices', 'eleven': '/v1/text-to-speech/', 'openai': '/v1/audio/speech', 'state': '/__fixture/state'}
TEXT = 'Talkie synthetic TTS fixture.'
DELAYED_TEXT = 'Talkie synthetic delayed TTS fixture.'
SURVIVOR_TEXT = 'Talkie synthetic surviving TTS fixture.'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--daemon', type=Path, required=True)
    parser.add_argument('--probe', type=Path, required=True)
    parser.add_argument('--output-root', type=Path, default=Path.home() / 'Library/Caches/codex-builds/talkie-vox-tts-validation')
    args = parser.parse_args()
    for executable in [args.daemon, args.daemon.with_name('voxttsd'), args.probe]:
        if not executable.is_file() or not os.access(executable, os.X_OK):
            parser.error(f'Build executable first: {executable}')
    root = args.output_root.expanduser().absolute()
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = root.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        parser.error('Output root must be a private same-user directory, not a symlink.')
    sock = root / 'vox.sock'
    if sock.exists() or sock.is_symlink():
        parser.error('Refusing an existing private socket.')
    output = root / time.strftime('run-%Y%m%dT%H%M%SZ', time.gmtime())
    output.mkdir(mode=0o700)
    home = root / 'vox-home'
    home.mkdir(mode=0o700, exist_ok=True)
    if home.is_symlink() or home.stat().st_uid != os.getuid() or home.stat().st_mode & 0o077:
        parser.error('Unsafe isolated Vox home.')
    first, second, invalid = ['fixture-' + secrets.token_hex(24) for _ in range(3)]
    accounts = {first: 'a', second: 'b'}
    lock = threading.Lock()
    events = []
    state = {provider: {'delayedStarted': False, 'delayedCompleted': False, 'delayedWriteFailed': False, 'delayedPeerClosedBeforeResponse': False, 'survivorStarted': False, 'survivorCompleted': False} for provider in ['elevenlabs', 'openai']}

    def audio(account):
        stream = io.BytesIO()
        with wave.open(stream, 'wb') as wav:
            wav.setnchannels(1); wav.setsampwidth(2); wav.setframerate(44100)
            frequency = 440 if account == 'a' else 660
            wav.writeframes(b''.join(struct.pack('<h', int(1500 * math.sin(i * frequency * 2 * math.pi / 44100))) for i in range(4410)))
        return stream.getvalue()

    class Vendor(BaseHTTPRequestHandler):
        def log_message(self, *_): pass
        def reply(self, status, body, content_type='application/json', delayed=False, provider=None):
            try:
                self.send_response(status)
                self.send_header('Content-Type', content_type)
                self.send_header('Content-Length', str(len(body)))
                self.send_header('Connection', 'close')
                self.end_headers(); self.wfile.write(body); self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                if delayed:
                    with lock: state[provider]['delayedWriteFailed'] = True
        def do_GET(self):
            path = urlparse(self.path).path
            if path == PATHS['state']:
                provider = parse_qs(urlparse(self.path).query).get('provider', ['elevenlabs'])[0]
                with lock: body = json.dumps(state.get(provider, {})).encode()
                self.reply(200, body); return
            self.handle_vendor(path, None)
        def do_POST(self):
            length = int(self.headers.get('Content-Length', '0'))
            if not 0 < length <= 16384:
                self.reply(400, b'{}'); return
            try: body = json.loads(self.rfile.read(length))
            except (ValueError, TypeError): self.reply(400, b'{}'); return
            self.handle_vendor(urlparse(self.path).path, body)
        def handle_vendor(self, path, body):
            provider = 'openai' if path == PATHS['openai'] else 'elevenlabs'
            key = self.headers.get('Authorization', '').removeprefix('Bearer ') if provider == 'openai' else self.headers.get('xi-api-key', '')
            account = accounts.get(key)
            text = (body or {}).get('input' if provider == 'openai' else 'text', '')
            with lock: events.append({'provider': provider, 'path': path, 'method': self.command, 'account': account or 'rejected', 'noStore': self.headers.get('Cache-Control') == 'no-store'})
            if not account:
                # Malicious reflected response: clients/daemon must not expose it.
                self.reply(401, json.dumps({'detail': key + ' ' + text}).encode()); return
            if provider == 'elevenlabs' and self.headers.get('Cache-Control') != 'no-store':
                self.reply(400, b'{"detail":"fixture requires no-store"}'); return
            if path == PATHS['voices'] and self.command == 'GET':
                self.reply(200, json.dumps({'voices': [{'voice_id': 'fixture-' + account, 'name': 'Fixture account ' + account, 'verified_languages': [{'locale': 'en-US'}]}]}).encode()); return
            if provider == 'openai':
                valid = path == PATHS['openai'] and body.get('model') == 'gpt-4o-mini-tts' and body.get('voice') == 'alloy' and body.get('response_format') == 'wav'
            else:
                valid = path == PATHS['eleven'] + 'fixture-' + account and body.get('model_id') == 'eleven_flash_v2_5' and parse_qs(urlparse(self.path).query).get('output_format') == ['wav_44100']
            if not valid or text not in [TEXT, DELAYED_TEXT, SURVIVOR_TEXT]:
                self.reply(400, b'{"detail":"fixture request contract mismatch"}'); return
            survivor = text == SURVIVOR_TEXT
            if survivor:
                with lock: state[provider]['survivorStarted'] = True
                time.sleep(.5)
            delayed = text == DELAYED_TEXT
            if delayed:
                with lock: state[provider]['delayedStarted'] = True
                deadline = time.monotonic() + 3
                while time.monotonic() < deadline:
                    readable, _, _ = select.select([self.connection], [], [], .05)
                    if readable:
                        try: closed = not self.connection.recv(1, socket.MSG_PEEK)
                        except (ConnectionResetError, OSError): closed = True
                        if closed:
                            with lock:
                                state[provider]['delayedPeerClosedBeforeResponse'] = True
                                state[provider]['delayedCompleted'] = True
                            return
            self.reply(200, audio(account), 'audio/wav', delayed, provider)
            if delayed:
                with lock: state[provider]['delayedCompleted'] = True
            if survivor:
                with lock: state[provider]['survivorCompleted'] = True

    server = ThreadingHTTPServer(('127.0.0.1', 0), Vendor)
    thread = threading.Thread(target=server.serve_forever, daemon=True); thread.start()
    base = f'http://127.0.0.1:{server.server_port}'
    env = os.environ.copy()
    for key in list(env):
        if key in ['VOX_RUNTIME_PATH', 'ELEVENLABS_API_KEY', 'OPENAI_API_KEY', 'OPENAI_KEY', 'NV_API_KEY', 'NVIDIA_API_KEY', 'GROQ_API_KEY', 'GEMINI_API_KEY', 'GOOGLE_API_KEY', 'MINIMAX_API_KEY']:
            env.pop(key)
    env.update(VOX_HOME=str(home), VOX_SOCKET_PATH=str(sock), VOX_AUTH_TOKEN=secrets.token_hex(32),
               ELEVENLABS_BASE_URL=base, OPENAI_BASE_URL=base + '/v1')
    probe_env = dict(env, TALKIE_VOX_TTS_FIXTURE='1', TALKIE_TTS_FIXTURE_KEY_A=first,
                     TALKIE_TTS_FIXTURE_KEY_B=second, TALKIE_TTS_FIXTURE_KEY_INVALID=invalid)
    metadata = {name: hashlib.sha256(path.read_bytes()).hexdigest() for name, path in [('daemonSHA256', args.daemon), ('providerSHA256', args.daemon.with_name('voxttsd')), ('probeSHA256', args.probe)]}
    metadata.update(scope='real private daemon and bundled TTS provider; local cloud fixtures, real system TTS, no playback', globalElevenKey=False, globalOpenAIKey=False, loanKeysInDaemonEnvironment=False)
    child_ids = []
    try:
        with (output / 'daemon.log').open('w') as log:
            daemon = subprocess.Popen([str(args.daemon.absolute())], env=env, stdout=log, stderr=log)
            metadata['daemonPID'] = daemon.pid
            probe_env['TALKIE_TTS_FIXTURE_DAEMON_PID'] = str(daemon.pid)
            try:
                deadline = time.monotonic() + 10
                while not sock.exists() and time.monotonic() < deadline:
                    if daemon.poll() is not None: raise RuntimeError('Private TTS daemon exited')
                    time.sleep(.1)
                result = subprocess.run([str(args.probe.absolute()), 'daemon-tts'], env=probe_env, capture_output=True, text=True, timeout=240)
                (output / 'probe.json').write_text(result.stdout)
                (output / 'probe.stderr').write_text(result.stderr)
                children = subprocess.run(['pgrep', '-P', str(daemon.pid)], capture_output=True, text=True)
                child_ids = [int(pid) for pid in children.stdout.split()]
                if result.returncode: raise RuntimeError('Talkie TTS probe failed; inspect the private evidence directory')
                time.sleep(3.5)
                with lock: snapshot = {'requests': list(events), 'cancellation': dict(state)}
                # Account keys are never put into fixture logs or artifacts.
                (output / 'vendor-summary.json').write_text(json.dumps(snapshot, indent=2) + '\n')
                if not all(observation['delayedPeerClosedBeforeResponse'] for observation in snapshot['cancellation'].values()):
                    raise RuntimeError('Outgoing TTS vendor cancellation was not observed for both providers')
                metadata['loanedCredentialLeakDetected'] = False
                for path in home.rglob('*'):
                    if path.is_file():
                        data = path.read_bytes()
                        if any(key.encode() in data for key in [first, second, invalid]):
                            metadata['loanedCredentialLeakDetected'] = True
                            raise RuntimeError('A loaned provider key leaked into the isolated Vox store')
                for path in [output / 'daemon.log', output / 'probe.stderr', output / 'probe.json']:
                    if any(key.encode() in path.read_bytes() for key in [first, second, invalid]):
                        metadata['loanedCredentialLeakDetected'] = True
                        raise RuntimeError('A loaned provider key leaked into diagnostics')
            finally:
                children = subprocess.run(['pgrep', '-P', str(daemon.pid)], capture_output=True, text=True)
                child_ids = [int(pid) for pid in children.stdout.split()]
                fingerprints = {pid: subprocess.run(['ps', '-p', str(pid), '-o', 'lstart=,comm='], capture_output=True, text=True).stdout for pid in child_ids}
                daemon.terminate()
                try: daemon.wait(timeout=15)
                except subprocess.TimeoutExpired: daemon.kill(); daemon.wait()
                # Helpers normally exit on stdin EOF; record only this daemon's descendants.
                metadata['ownedProviderPIDs'] = child_ids
                metadata['forcedHelperCleanupPIDs'] = []
                for pid in child_ids:
                    deadline = time.monotonic() + 3
                    while time.monotonic() < deadline:
                        current = subprocess.run(['ps', '-p', str(pid), '-o', 'lstart=,comm='], capture_output=True, text=True).stdout
                        if not current: break
                        time.sleep(.1)
                    else:
                        current = subprocess.run(['ps', '-p', str(pid), '-o', 'lstart=,comm='], capture_output=True, text=True).stdout
                        executable = subprocess.run(['ps', '-p', str(pid), '-o', 'comm='], capture_output=True, text=True).stdout.strip()
                        if current == fingerprints[pid] and Path(executable).resolve() == args.daemon.with_name('voxttsd').resolve():
                            os.kill(pid, signal.SIGTERM)
                            metadata['forcedHelperCleanupPIDs'].append(pid)
                        elif current:
                            metadata['unverifiedSurvivingChildPID'] = pid
                with lock: snapshot = {'requests': list(events), 'cancellation': dict(state)}
                (output / 'vendor-summary.json').write_text(json.dumps(snapshot, indent=2) + '\n')
    finally:
        server.shutdown(); server.server_close(); thread.join(timeout=5)
        (output / 'metadata.json').write_text(json.dumps(metadata, indent=2) + '\n')
    print(f'Talkie real Vox TTS verification passed; evidence: {output}')


if __name__ == '__main__':
    main()
