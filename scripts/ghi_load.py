"""Run only on the disposable emulator initialized by smoke_android_fresh_grid."""
import json, time, re, statistics, traceback
from pathlib import Path
import android_document_audit as a
from profile_android_resources import sample
from benchmark_android_cold_launch import adb, PACKAGE, ACTIVITY

out=Path('startup-results')
r={}
def shell(*args): return adb("shell",*args)
def now():return time.monotonic()
def ms(start): return round(1000*(now()-start))
def log():return adb("logcat","-d","-v","brief")
def alive():a.require(shell('pidof',PACKAGE)==pid,'process changed')
def bench():
    global pid
    a.require(shell("getprop","ro.kernel.qemu")=="1","disposable emulator only")
    shell("wm","size","1080x2400")
    shell("wm","density","320")
    a.restart()
    pid=shell('pidof',PACKAGE)
    r['warm']=[]
    for i in range(7):
        shell('input','keyevent','HOME')
        time.sleep(1)
        t=now()
        res=shell('am','start','-W','-n',ACTIVITY)
        r['warm'].append({'wall_ms':ms(t),'result':res})
        alive()
    shell('am','force-stop',PACKAGE)
    # A valid large one-page fixture with a large comment before the page stream.
    path='/sdcard/Download/A000.pdf'
    data=a.pdf('Large')
    cut=data.index(b'1 0 obj')
    old=int(data.split(b'startxref\n')[1].splitlines()[0])
    pad=(b'%'+b'x'*126+b'\n')*262144
    xref=re.sub(rb'(?m)^(\d{10}) 00000 n',lambda m: b'%010d 00000 n'%(int(m[1])+len(pad)),data[old:])
    data=data[:cut]+pad+data[cut:old]+xref.replace(b'startxref\n'+str(old).encode(),b'startxref\n'+str(old+len(pad)).encode())
    r['large_bytes']=len(data)
    for f,b in [('A000',data),('fixture',a.pdf('second'))]:
        Path('/tmp/'+f+'.pdf').write_bytes(b)
        adb('push','/tmp/'+f+'.pdf','/sdcard/Download/'+f+'.pdf')
    shell('cd /sdcard/Download && for i in $(seq 1 120); do cp fixture.pdf z$i.pdf; done')
    a.scan(path)
    time.sleep(2)
    a.restart()
    pid=shell('pidof',PACKAGE)
    a.tab('Phone')
    adb('logcat','-c')
    node=a.visible('Download')
    start=now()
    a.tap(node)
    a.visible('A000.pdf')
    r['folder_visible_upper_ms']=ms(start)
    r['seed_count']=122
    r['initial_rows']=[a.norm(n) for n in a.capture() if '.pdf' in a.norm(n)][:6]
    shell('dumpsys','gfxinfo',PACKAGE,'reset')
    layers=shell('dumpsys','SurfaceFlinger','--list').splitlines()
    layer=next((l for l in layers if 'SurfaceView' in l and PACKAGE in l and 'BLAST' in l),'')
    r['layer']=layer
    frames=set()
    samples=r['memory']=[]
    start=now()
    for i in range(12):
        alive()
        samples.append(sample())
        y1,y2=(1850,720) if i%2==0 else (720,1850)
        shell('for i in $(seq 1 10); do input swipe 540 %d 540 %d 280; done'%(y1,y2))
        if layer:
            import shlex
            latency=shell('dumpsys SurfaceFlinger --latency '+shlex.quote(layer))
            for line in latency.splitlines()[1:]:
                fields=line.split()
                if len(fields)==3 and fields[1].isdigit() and 0<int(fields[1])<2**62:frames.add(int(fields[1]))
        if i==5:r['mid_rows']=[a.norm(n) for n in a.capture() if '.pdf' in a.norm(n)][:6]
    r['stress_seconds']=round(now()-start,2)
    r['surface_timestamps']=sorted(frames)
    (out/'gfx.txt').write_text(shell('dumpsys','gfxinfo',PACKAGE,'framestats'))
    r['thumbnail_log_count']=log().count('DOCSGRID_THUMBNAIL')
    # RUNNING_CRITICAL is a foreground signal. HOME can already set a
    # background trim level and make Android reject a foreground request.
    shell('am','send-trim-memory',PACKAGE,'RUNNING_CRITICAL')
    r['foreground_trim_sent']=True
    time.sleep(1)
    alive()
    shell('input','keyevent','HOME')
    time.sleep(5)
    shell('am','start','-W','-n',ACTIVITY)
    time.sleep(3)
    alive()
    r['after_trim']=sample()
    r['source_unchanged']=a.file_hash(path)==a.digest(data)
    a.require(r['source_unchanged'],'source bytes changed')
    a.restart()
    a.tab('Phone')
    if not any('A000.pdf' in a.norm(n) for n in a.capture()):a.tap(a.visible('Download'))
    a.visible('A000.pdf')
    a.action('A000.pdf','Move to Grid')
    a.see('Move PDF to Grid')
    t=now()
    a.click('Move')
    rows=a.wait('large PDF commit',lambda:a.database() or None,100)
    r['move_upper_ms']=ms(t)
    row=rows[0]
    from urllib.parse import unquote,urlparse
    saved=unquote(urlparse(row['storage_uri']).path)
    a.require(row['sha256']==a.digest(data)==a.file_hash(saved),'large file digest mismatch')
    r['verified']=True
    adb('logcat','-c')
    t=now()
    a.tab('Grid')
    a.visible('A000.pdf')
    a.wait('thumbnail',lambda:'DOCSGRID_THUMBNAIL revision_' in log(),45)
    r['thumbnail_upper_ms']=ms(t)
    r['thumb']=[l for l in log().splitlines() if 'DOCSGRID_THUMBNAIL' in l][:3]
    r['success']=True
try:bench()
except Exception:
    r['error']=traceback.format_exc()
    r['ui']=[a.norm(n) for n in a.last][:40]
    raise
finally:
    (out/'load.json').write_text(json.dumps(r,indent=2))
