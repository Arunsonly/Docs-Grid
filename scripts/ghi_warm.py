"""Distinguish Android WARM from task HOT, only on a disposable emulator."""
import json, re, time, statistics
from pathlib import Path
from benchmark_android_cold_launch import adb, ACTIVITY, PACKAGE
from profile_android_resources import proc_cpu_snapshot
from smoke_android_fresh_grid import nodes, label
from android_document_audit import restart
out=Path('startup-results')
r={'HOT':[],'WARM':[],'observations':[]}
def shell(*a): return adb("shell",*a)
def start(flags):
    return shell('am','start','-W','-f',flags,'-a','android.intent.action.MAIN','-c','android.intent.category.LAUNCHER','-n',ACTIVITY)
def run():
    restart()
    # Recreate the launch activity while retaining the application process.
    # CLEAR_TASK affects the task stack only, never files or application data.
    # NO_HISTORY ensures HOME finishes that activity on the disposable AVD.
    for flags in ['0x10000000', '0x50008000', '0x10008000']:
        if flags == '0x50008000':
            start(flags)
            time.sleep(5)
        if flags == '0x10008000' and len(r['WARM']) >= 7:
            break
        for i in range(7):
            pid=shell('pidof',PACKAGE)
            shell('input','keyevent','HOME')
            time.sleep(2)
            response=start(flags)
            same=bool(pid) and pid==shell('pidof',PACKAGE)
            state=re.search(r'LaunchState:\s*(\w+)',response)[1]
            duration=int(re.search(r'TotalTime:\s*(\d+)',response)[1])
            r['observations'].append([state,duration,same,flags])
            if same and state in ('HOT','WARM'): r[state].append(duration)
            time.sleep(3)
    restart()
    pid=shell('pidof',PACKAGE)
    ui=nodes()
    def target(i):
        node=next(n for n in ui if f'Tab {i} of 3' in label(n))
        x,y,w,h=map(int,re.findall(r'\d+',node.get('bounds')))
        return str((x+w)//2)+' '+str((y+h)//2)
    taps=';'.join('input tap '+target(i)+'; sleep 0.33' for i in [1,3,2])
    for mode in ['idle','navigation']:
        first=proc_cpu_snapshot(pid)
        if mode=='idle':time.sleep(12)
        else:shell('for n in $(seq 1 10); do '+taps+'; done')
        last=proc_cpu_snapshot(pid)
        assert first[1]==last[1] and first[3]==last[3]
        r[mode+'_cpu_percent_of_one_core']=round(100*first[3]*(last[0]-first[0])/(last[2]-first[2]),2)
    assert len(r['HOT']) and len(r['WARM']), r
    r['passed']=True
assert shell('getprop','ro.kernel.qemu')=='1'
try:run()
finally:
    (out/'warm.json').write_text(json.dumps(r,indent=2))
