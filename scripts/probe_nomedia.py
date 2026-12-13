"""One-shot comparison of public MediaStore queries against disposable Android fixtures."""
import argparse
import io
import json
import subprocess
import tarfile
import tempfile
import time
from pathlib import Path

from smoke_android_upgrade import fixture_pdf

PKG = 'org.docsgrid.nomediaprobe'
ROOTS = ['Download', 'Documents', 'Pictures', 'Android/media/org.docsgrid.fixture', 'DGShared']


def adb(*args):
    return subprocess.check_output(['adb', *args], text=True, timeout=150).strip()


def folder(i):
    return f'{ROOTS[i % 5]}/DGProbe/batch{i // 5}/case{i:03d}'


def payload(i, path):
    return {f'{path}/.nomedia', f'{path}/a{i}.pdf', f'{path}/Private/nested/b{i}.pdf'}


def put(tmp, paths):
    pdf = fixture_pdf()
    archive = tmp / 'sample.tar'
    with tarfile.open(archive, 'w') as tar:
        for path in sorted(paths):
            data = pdf if path.endswith('.pdf') else b''
            entry = tarfile.TarInfo(path)
            entry.size = len(data)
            tar.addfile(entry, io.BytesIO(data))
    adb('push', str(archive), '/data/local/tmp/dgprobe.tar')
    adb('shell', 'tar -xf /data/local/tmp/dgprobe.tar -C /sdcard')


def measure(stage, expected, api):
    adb('shell', 'am', 'start', '-W', '-n', PKG + '/.Probe', '--es', 'id', stage)
    for _ in range(130):
        raw = adb('shell', f'run-as {PKG} cat files/{stage} 2>/dev/null || true')
        if raw.startswith('{'):
            break
        time.sleep(1)
    else:
        raise RuntimeError('Missing probe output: ' + adb('logcat', '-d', '-t', '60', 'AndroidRuntime:E', '*:S'))
    r = json.loads(raw)
    if 'error' in r or r['uid'] < 10000 or r['api'] != api:
        raise RuntimeError(str(r.get('error', 'incorrect app identity')))
    if set(r['disk']) != expected:
        raise RuntimeError('Fixture mismatch: ' + str(sorted(expected ^ set(r['disk']))[:8]))
    markers = {p for p in expected if p.endswith('/.nomedia')}
    pdfs = expected - markers
    found = set(r['markers'])
    indexed = set(r['pdfs'])
    covered = {p for p in pdfs if any(p.startswith(m[:-8]) for m in markers & found)}
    missing = pdfs - indexed - covered
    r.update(stage=stage, missingMarkers=sorted(markers - found), staleMarkers=sorted(found - markers),
             missingPdfs=sorted(missing), stalePdfs=sorted(indexed - pdfs),
             summary=dict(actual=len(markers), found=len(found & markers), stale=len(found - markers),
                          totalPdfs=len(pdfs), indexed=len(indexed & pdfs), missed=len(missing)))
    print(stage, r['summary'], flush=True)
    return r


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--api', required=True, type=int, choices=[30, 34])
    parser.add_argument('--output', type=Path, required=True)
    a = parser.parse_args()
    if adb('shell', 'getprop', 'ro.kernel.qemu') != '1' or int(adb('shell', 'getprop', 'ro.build.version.sdk')) != a.api:
        raise RuntimeError('Disposable test emulator required')
    for root in ROOTS:
        if adb('shell', f'test ! -e /sdcard/{root}/DGProbe && echo clean') != 'clean':
            raise RuntimeError('Fixture exists')
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        subprocess.run(['bash', str(Path(__file__).parent / 'nomedia_probe/build.sh'), str(tmp)], check=True)
        adb('shell', 'appops', 'set', PKG, 'MANAGE_EXTERNAL_STORAGE', 'allow')
        expected = {f'{root}/DGProbe/control.pdf' for root in ROOTS}
        for i in range(100):
            expected.update(payload(i, folder(i)))
        put(tmp, expected)
        reports = []

        def check(name):
            result = measure(name, expected, a.api)
            reports.append(result)
            a.output.parent.mkdir(parents=True, exist_ok=True)
            a.output.write_text(json.dumps(reports, indent=2))

        check('initial')
        time.sleep(10)
        check('settled')
        check('scaninitial')
        active = reports[-1]['pid']

        def change(start):
            commands = []
            for i in range(start, start + 5):
                old = folder(i)
                new = old + 'Renamed'
                commands.append(f'mv /sdcard/{old} /sdcard/{new}')
                expected.difference_update(payload(i, old))
                expected.update(payload(i, new))
                marker = folder(i + 5) + '/.nomedia'
                commands.append('rm /sdcard/' + marker)
                expected.remove(marker)
                other = folder(i + 10)
                commands.append(f'mv /sdcard/{other}/.nomedia /sdcard/{other}/marker.off')
                expected.remove(other + '/.nomedia')
            adb('shell', ' && '.join(commands))
            extra = set()
            for i in range(start + 100, start + 115):
                extra.update(payload(i, folder(i)))
            put(tmp, extra)
            expected.update(extra)

        change(0)
        check('live')
        time.sleep(15)
        check('livelater')
        if reports[-1]['pid'] != active:
            raise RuntimeError('probe restarted during live changes')
        check('scanlive')
        adb('shell', 'am', 'force-stop', PKG)
        change(20)
        time.sleep(10)
        if adb('shell', f'pidof {PKG} || true'):
            raise RuntimeError('probe must stay stopped')
        check('restart')
        check('scanrestart')
        time.sleep(10)
        check('final')


if __name__ == '__main__':
    main()
