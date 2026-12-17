"""Only for a fresh, disposable CI emulator. Uses generated PDFs."""
import json
import re
import subprocess
import sys
import time
import traceback
import android_document_audit as a

a.OUT.mkdir(exist_ok=True)
adb = a.adb
report = {'passed': a.checks}
try:
    adb("logcat", "-c")
    a.run('grid', sys.argv[1])
    identity = a.record(a.R, True)
    def retain(stage):
        a.restart()
        a.record(a.R, True, identity=identity)
        a.check_file(a.SRC + '/' + a.C, 'C')
        a.passed(stage)
    retain('force-stop')
    adb('shell', 'svc', 'wifi', 'disable')
    adb('shell', 'svc', 'data', 'disable')
    retain('offline startup')
    before = adb("logcat", "-d", "-v", "brief")
    (a.OUT/"before-reboot.txt").write_text(before)
    adb('reboot')
    time.sleep(6)
    adb('wait-for-device')
    a.wait('boot', lambda: adb('shell','getprop','sys.boot_completed') == '1', 180)
    adb('root')
    adb('wait-for-device')
    adb('shell','wm','dismiss-keyguard')
    a.wait('shared volume', lambda: 'auditC.pdf' in adb('shell','ls',a.SRC), 60)
    retain('emulator restart')
    log = adb('shell','monkey','-p',a.PACKAGE,'-s','12148','--pct-syskeys','0','--pct-appswitch','0','--throttle','100','250')
    (a.OUT/'monkey.txt').write_text(log)
    a.require('Events injected: 250' in log and 'aborted' not in log.lower(), 'Monkey incomplete')
    retain('after 250 events')
    lines=before+'\n'+adb('logcat','-d','-v','brief')
    (a.OUT/'runtime.txt').write_text(lines)
    errors=[s for s in lines.splitlines() if re.search(r'ANR in com.docsgrid.mobile|FATAL EXCEPTION|Unhandled Exception|E/flutter.*ERROR:flutter|Fatal signal',s)]
    a.require(not errors, str(errors[:10]))
    a.passed('runtime clean')
    report['success']=True
except Exception:
    report['error']=traceback.format_exc()
    report['ui']=[a.label(n) for n in a.last]
    with (a.OUT/'failure.png').open('wb') as out:
        subprocess.run(['adb','exec-out','screencap','-p'],stdout=out,timeout=15)
    raise
finally:
    (a.OUT/'def.json').write_text(json.dumps(report,indent=2))
