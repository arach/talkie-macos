#!/usr/bin/env python3
"""Opt-in real-model verification; never replaces an installed app or daemon.

Requires macOS `say`, ffmpeg, a built voxd with private PCM support, and a built
Talkie speech probe. The runner passes authentication only in child process
environments; the private host may publish its owner-only runtime capability.
Outputs contain synthetic audio, counts, timings and process diagnostics only.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import secrets
import shutil
import stat
import subprocess
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--daemon', type=Path, required=True)
    parser.add_argument('--probe', type=Path, required=True)
    parser.add_argument('--discovery-only', action='store_true', help='Verify real private runtime discovery in two fresh clients without loading a model')
    parser.add_argument('--agent', type=Path, help='Actual dev Agent executable; opt into reduced-boot speech verification instead of client-only checks')
    parser.add_argument('--output-root', type=Path, default=Path.home() / 'Library/Caches/codex-builds/talkie-vox-daemon-validation')
    args = parser.parse_args()
    if args.discovery_only and args.agent:
        parser.error('Use --discovery-only without --agent; it performs no inference.')
    for executable in [args.daemon, args.probe] + ([args.agent] if args.agent else []):
        if not executable.is_file() or not os.access(executable, os.X_OK):
            parser.error(f'Build executable first: {executable}')
    ffmpeg = shutil.which('ffmpeg')
    if not ffmpeg or not Path('/usr/bin/say').exists():
        parser.error('This synthetic test requires macOS say and ffmpeg.')
    root = args.output_root.expanduser().absolute()
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = root.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        parser.error('Output root must be a same-user private directory, not a symlink.')
    sock = root / 'vox.sock'
    if sock.exists() or sock.is_symlink():
        parser.error('Refusing an existing socket. Stop its owner before retrying.')
    output = root / time.strftime('run-%Y%m%dT%H%M%SZ', time.gmtime())
    output.mkdir(mode=0o700)
    home = root / 'vox-home'
    home.mkdir(mode=0o700, exist_ok=True)
    if home.is_symlink() or home.stat().st_uid != os.getuid() or home.stat().st_mode & 0o077:
        parser.error('Unsafe isolated Vox store.')
    text = ('This is a synthetic speech test for the Talkie migration. The shared voice service should return '
            'the final word correctly, publish partial text before recording stops, and keep one Neural Engine '
            'model outside the agent process. The final word is watermelon.')
    subprocess.run(['/usr/bin/say', '-r', '170', '-o', str(output / 'synthetic.aiff'), text], check=True)
    audio = output / 'synthetic.wav'
    subprocess.run([ffmpeg, '-hide_banner', '-loglevel', 'error', '-y', '-i', str(output / 'synthetic.aiff'),
                    '-ar', '16000', '-ac', '1', '-af', 'apad=pad_dur=3', str(audio)], check=True)
    env = os.environ.copy()
    # Never touch the installed service registry, credentials, history or model cache.
    env.pop('VOX_RUNTIME_PATH', None)
    env.update(VOX_HOME=str(home), VOX_SOCKET_PATH=str(sock), VOX_AUTH_TOKEN=secrets.token_hex(32), VOX_ASR_IDLE_SECONDS='60')
    metadata = {'daemon': str(args.daemon.absolute()), 'daemonSHA256': hashlib.sha256(args.daemon.read_bytes()).hexdigest(),
                'probeSHA256': hashlib.sha256(args.probe.read_bytes()).hexdigest(), 'capture': 'synthetic say + 3s trailing silence, mono 16kHz, paced 80ms packets'}
    if args.agent:
        metadata['agentExecutable'] = str(args.agent.absolute())
        metadata['agentSHA256'] = hashlib.sha256(args.agent.read_bytes()).hexdigest()
        dylib = args.agent.with_name('TalkieAgent.debug.dylib')
        if dylib.exists():
            metadata['agentDebugDylibSHA256'] = hashlib.sha256(dylib.read_bytes()).hexdigest()
    (output / 'metadata.json').write_text(json.dumps(metadata, indent=2) + '\n')

    client_env = env.copy()
    if args.discovery_only:
        client_env.pop('VOX_SOCKET_PATH')
        client_env.pop('VOX_AUTH_TOKEN')
        metadata['discovery'] = 'two fresh clients, private runtime capability only; no endpoint/token env'
        (output / 'metadata.json').write_text(json.dumps(metadata, indent=2) + '\n')

    def probe(command):
        argv = [str(args.probe.absolute()), command]
        if command in ['daemon-file', 'daemon-stream']:
            argv += [str(audio), '--expect-tail', 'watermelon']
        result = subprocess.run(argv, env=client_env, capture_output=True, text=True, timeout=720)
        (output / (command + '.json')).write_text(result.stdout)
        (output / (command + '.stderr')).write_text(result.stderr)
        if result.returncode:
            raise RuntimeError(f'{command} failed; inspect the private evidence directory {output}')
        return json.loads(result.stdout)

    def footprint(stage, pid):
        result = subprocess.run(['/usr/bin/vmmap', '-summary', str(pid)], capture_output=True, text=True, timeout=45)
        (output / (stage + '-vmmap.txt')).write_text(result.stdout + result.stderr)
        if result.returncode:
            raise RuntimeError(f'Could not measure {stage} footprint')

    with (output / 'daemon.log').open('w') as log:
        daemon = subprocess.Popen([str(args.daemon.absolute())], env=env, stdout=log, stderr=log)
        metadata['pid'] = daemon.pid
        (output / 'metadata.json').write_text(json.dumps(metadata, indent=2) + '\n')
        try:
            deadline = time.monotonic() + 10
            while (not sock.exists() or (args.discovery_only and not (home / 'runtime.json').exists())) and time.monotonic() < deadline:
                if daemon.poll() is not None:
                    raise RuntimeError(f'Validation daemon exited; inspect {output}')
                time.sleep(.1)
            if not sock.exists():
                raise RuntimeError('Validation daemon did not create its private socket')
            if args.discovery_only:
                capability = home / 'runtime.json'
                info = capability.lstat()
                if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o600:
                    raise RuntimeError('The host did not publish an owner-only regular capability')
                for _ in range(2):
                    discovered = probe('daemon-status')
                    if discovered['health']['pid'] != daemon.pid:
                        raise RuntimeError('Discovered an unexpected daemon')
                footprint('discovery', daemon.pid)
            elif args.agent:
                agent_env = dict(env, TALKIE_VOX_VERIFICATION='1')
                with (output / 'agent.stdout').open('w') as stdout, (output / 'agent.stderr').open('w') as stderr:
                    process = subprocess.Popen([str(args.agent.absolute()), '--vox-verify-audio', str(audio),
                                                '--vox-verify-output', str(output)], env=agent_env, stdout=stdout, stderr=stderr)
                    try:
                        returncode = process.wait(timeout=900)
                    except subprocess.TimeoutExpired:
                        process.terminate()
                        try:
                            process.wait(timeout=15)
                        except subprocess.TimeoutExpired:
                            process.kill()
                            process.wait()
                        raise RuntimeError('Agent verification timed out; owned process stopped')
                if returncode:
                    raise RuntimeError(f'Dev Agent verification failed; inspect {output}')
            else:
                probe('daemon-status')
                footprint('cold', daemon.pid)
                probe('daemon-warmup')
                footprint('warm', daemon.pid)
                probe('daemon-file')
                footprint('file', daemon.pid)
                streamed = probe('daemon-stream')
                if not streamed.get('endOfUtteranceEvents'):
                    raise RuntimeError('No acoustic endpoint arrived during the synthetic trailing silence')
                footprint('stream', daemon.pid)
            if not args.discovery_only:
                time.sleep(65)
                after_idle = probe('daemon-status')
                (output / 'idle-status.json').write_text(json.dumps(after_idle, indent=2) + '\n')
                preloaded_asr = [model for model in after_idle.get('models', {}).get('models', [])
                                 if model.get('preloaded') and (model.get('id') == 'parakeet:v3' or model.get('backend') == 'coreml-streaming')]
                if preloaded_asr or after_idle['before'].get('modelId') or after_idle['before'].get('activeSessionId'):
                    raise RuntimeError('Isolated model did not unload after idle timeout')
                footprint('idle', daemon.pid)
        finally:
            daemon.terminate()
            try:
                daemon.wait(timeout=15)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait()
    if args.discovery_only and ((home / 'runtime.json').exists() or sock.exists()):
        raise RuntimeError('Owned private capability/socket was not removed on shutdown')
    print(f'Real private Vox verification passed; evidence: {output}')


if __name__ == '__main__':
    main()
