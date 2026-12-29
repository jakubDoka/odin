#!/usr/bin/env python3
"""Exercise odinc's IDE snapshot protocol through the freestanding ABI host."""

import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import tempfile


TRUEOS = Path(__file__).resolve().parent
BUILD = TRUEOS / 'build'


def request(directory: Path, files: list[tuple[str, bytes]], *, backend='odinc') -> tuple[Path, dict]:
    output = directory / 'built.bp'
    value = {
        'version': 1,
        'workspace_epoch': 42,
        'build_id': 7,
        'project': 'hello',
        'revision_id': 3,
        'backend': backend,
        'entry': 'main.odin',
        'files': [
            {'path': path, 'bytes': list(data), 'mode': 0o100644}
            for path, data in files
        ],
        'output_path': str(output),
        'result_path': str(directory / 'result.json'),
    }
    path = directory / 'request.json'
    path.write_text(json.dumps(value))
    return path, value


def build(executable: Path, request_path: Path) -> subprocess.CompletedProcess:
    return subprocess.run(
        [str(executable), '--ide-build', str(request_path)],
        cwd=BUILD / 'sdk',
        env={**os.environ, 'TRUEOS_TEST_QUIET': '1', 'TRUEOS_TEST_PROJECT_FILES_FROM_MEMORY': '1'},
        timeout=120,
        capture_output=True,
    )


def verify_result(directory: Path, submitted: dict, process: subprocess.CompletedProcess, success: bool) -> None:
    result_path = directory / 'result.json'
    encoded = result_path.read_text() if result_path.exists() else '<missing>'
    assert process.returncode == (0 if success else 1), (process.returncode, process.stderr, encoded)
    try:
        result = json.loads(encoded)
    except json.JSONDecodeError as error:
        raise AssertionError((process.returncode, process.stderr, repr(encoded))) from error
    assert result['success'] == success
    assert (result['workspace_epoch'], result['build_id'], result['project'], result['revision_id']) == (42, 7, 'hello', 3)
    if not success:
        assert result['artifact'] is None
        assert 'undeclared' in result['diagnostics'].lower(), result['diagnostics']
        assert 'main.odin' in result['diagnostics']
        return
    artifact = Path(submitted['output_path']).read_bytes()
    assert artifact[:4] == b'TRBP'
    raw_len = struct.unpack_from('<I', artifact, 20)[0]
    assert len(artifact) == 24 + raw_len
    assert artifact[24:28] == b'\x7fELF'
    assert result['artifact'] == {
        'path': submitted['output_path'],
        'bytes': len(artifact),
        'sha256': hashlib.sha256(artifact).hexdigest(),
    }


def main() -> None:
    raw = BUILD / 'odinc.raw.o'
    if not raw.is_file():
        raise SystemExit('build trueos/build/odinc.raw.o with build_compiler.py first')
    with tempfile.TemporaryDirectory(prefix='odinc-ide-') as temporary:
        root = Path(temporary)
        executable = root / 'odinc-host'
        subprocess.run([
            'gcc', '-std=c11', str(TRUEOS / 'test_host.c'), str(raw), '-lm', '-o', str(executable)
        ], check=True)

        success_dir = root / 'success'
        success_dir.mkdir()
        source = b'package main\nimport "helper"\nmain :: proc() { _ = helper.answer() }\n'
        path, submitted = request(success_dir, [
            ('main.odin', source),
            ('helper/answer.odin', b'package helper\nanswer :: proc() -> i32 { return 42 }\n'),
        ])
        verify_result(success_dir, submitted, build(executable, path), True)

        legacy_dir = root / 'legacy'
        legacy_dir.mkdir()
        path, submitted = request(legacy_dir, [
            ('main.odin', b'package main\nmain :: proc() {}\n'),
        ], backend='odin_son')
        verify_result(legacy_dir, submitted, build(executable, path), True)

        failure_dir = root / 'failure'
        failure_dir.mkdir()
        path, submitted = request(failure_dir, [
            ('main.odin', b'package main\nmain :: proc() { _ = missing }\n'),
        ])
        verify_result(failure_dir, submitted, build(executable, path), False)

    print('PASS: in-memory multi-file IDE build, legacy backend, diagnostics, and Blueprint SHA-256')


if __name__ == '__main__':
    main()
