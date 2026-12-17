"""Ten-minute foreground/background endurance run on a clean CI emulator."""
from pathlib import Path
import time, json, re
from benchmark_android_cold_launch import adb, PACKAGE, ACTIVITY
from smoke_android_fresh_grid import nodes, label
from profile_android_resources import sample

out=Path("startup-results")
assert adb("shell","getprop","ro.kernel.qemu")=="1"
def tabs():
    ui=nodes()
    assert not any("isn't responding" in label(n) or "keeps stopping" in label(n) for n in ui)
    centers=[]
    for i,name in enumerate(['Phone','Home','Grid'],1):
        tab=next(n for n in ui if ' '.join(label(n).split())==f'{name} Tab {i} of 3')
        a,b,c,d=map(int,re.findall(r'\d+',tab.get('bounds')))
        centers.append(f'{(a+c)//2} {(b+d)//2}')
    return centers
def check_pid():assert adb("shell","pidof",PACKAGE)==pid
adb("shell","am","start","-W","-n",ACTIVITY)
time.sleep(2)
pid=adb("shell","pidof",PACKAGE)
assert pid
buttons=tabs()
adb("logcat","-c")
start=time.monotonic()
r=dict(samples=[],cycles=0,backgrounds=0,success=False)
try:
    while time.monotonic()-start<600:
        check_pid()
        adb("shell",'; '.join('input tap '+buttons[i]+'; sleep 0.5' for i in [0,2,1]))
        r['cycles']+=1
        if r['cycles']%5==1:
            tabs()
            r['samples'].append(dict(seconds=round(time.monotonic()-start),**sample()))
        if r['cycles']%10==0:
            adb('shell','input','keyevent','HOME')
            time.sleep(3)
            adb('shell','am','start','-W','-n',ACTIVITY)
            r['backgrounds']+=1
            time.sleep(1)
    check_pid()
    tabs()
    time.sleep(5)
    r['end']=sample()
    r['elapsed_s']=round(time.monotonic()-start,1)
    lines=adb('logcat','-d','-v','brief').splitlines()
    r['errors']=[x for x in lines if re.search('ANR in com.docsgrid.mobile|FATAL EXCEPTION|Unhandled Exception|Fatal signal',x)]
    assert not r['errors']
    (out/'battery.txt').write_text(adb("shell","dumpsys","batterystats",PACKAGE))
    r['success']=True
finally:
    (out/'soak.json').write_text(json.dumps(r,indent=2))
