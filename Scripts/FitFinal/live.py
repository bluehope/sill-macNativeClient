"""Use only with an isolated 7478 Studio display, from the private results folder."""
import subprocess as sp
from pathlib import Path
import sys, time, re

if not __debug__:
    sys.exit("This runner requires assertions")
remote,address,*tags=sys.argv[1:]
if remote.startswith('-') or not re.fullmatch(r'[a-zA-Z0-9._@-]+',remote) or not re.fullmatch(r'[a-zA-Z0-9.:-]+',address):
    sys.exit("Use the known SSH name and paired network address")
ssh=['ssh','-x','-o','BatchMode=yes','-o','ConnectTimeout=4',remote]
root='cd "$HOME/Library/Caches/SillFit7478" || exit 1; '
def run(cmd):
    return sp.check_output(ssh+[root+cmd],timeout=8).strip().decode()
def action(name):
    run(f'kill -0 {stage} && echo {name} > next && mv next signal')
def event(cmd):
    Path('probe/tmp').write_text(cmd)
    Path('probe/tmp').replace('probe/in')
def until(fn,seconds):
    deadline=time.monotonic()+seconds
    while time.monotonic()<deadline:
        value=fn()
        if value:return value
        time.sleep(.13)
    raise RuntimeError("timeout "+str(fn))

def diagnostic(tag, log):
    if "loss" not in tag:
        grid='grid' in tag
        run('open -gn --stdout "$PWD/size.log" --stderr "$PWD/size.err" Size.app'+(' --args --grid' if grid else ''))
        try:
            until(lambda:re.search(r'^fixture \S+ [1-9]\d* true',log(),re.M),12)
            event('window')
            until(lambda:re.search(r'^state \S+ .*false',log().split(' window\n')[-1],re.M),6)
            time.sleep(1)
            for mode in ['host','client']:
                event('begin '+mode)
                time.sleep(.1)
                if grid:
                    for width in [919,1113,1381,1619,1977,2003,1677,1376,1077,953]:
                        if mode=='host':action('resizehost'+str(width))
                        else:event('size '+str(width))
                        time.sleep(.45 if mode=='host' else .7)
                elif 'drag' in tag:
                    widths=list(range(1920,1279,-32))+list(range(1328,2193,48))
                    if mode=='host':
                        script='for w in ' + ' '.join(map(str,widths)) + '; do echo resizehost$w > next && mv next signal; sleep 0.07; done'
                        run(script)
                    else:
                        for w in widths:
                            event('size '+str(w))
                            time.sleep(.125)
                else:
                    for width in [1856,2016,2176,2016,1856,1696,1536,1376,1536,1696]:
                        if mode=='host':action('resizehost'+str(width))
                        else:event('size '+str(width))
                        time.sleep(.40 if mode=='host' else .65)
                time.sleep(1.5)
                event('end '+mode)
                time.sleep(.2)
                log()
        finally:action('sizeend')
        return
def trial(tag):
    assert re.fullmatch('(base|early|fit|tail|tuned)(step|drag|grid|loss)[0-9]+',tag)
    run('test -z "$(lsof -t -iTCP:7478 -sTCP:LISTEN)" && test ! -e once && '
        'test -z "$(lsof -t -iTCP:7470 -iTCP:7473 -sTCP:ESTABLISHED)"')
    out=Path(f'logs/{tag}-viewer.log')
    with Path(f'logs/{tag}-host.log').open('x') as h,out.open('x') as v:
        pid=viewer=None
        action('idle-'+tag)
        event('init')
        print(time.strftime('%T'),tag)
        run(f"echo {tag} > trial && open -g ./Trial.command")
        listener='lsof -t -iTCP:7478 -sTCP:LISTEN'
        def log():
            if viewer.poll()!=None:raise RuntimeError('observer exit')
            return out.read_text()
        try:
            pid=until(lambda:run(f'if test -s once; then {listener}; fi'),10)
            assert pid.isdigit() and run(f'ps -p {pid} -o comm=')=='./ProbeHost'
            code=run('cat once && unlink once')
            assert code.isdigit() and len(code)==12
            viewer=sp.Popen([str(Path(f'bin/Viewer').resolve())],cwd='probe',stdin=sp.PIPE,stdout=v,stderr=v)
            viewer.stdin.write((address+'\n'+code+'\n').encode())
            viewer.stdin.close()
            until(lambda:re.search(r'^sample \S+ 5120 2880 ',log(),re.M),14)
            time.sleep(1.5)
            assert re.findall(r'^state \S+ (.*)$',log(),re.M)[-1].endswith(' true')
            if 'loss' not in tag:return diagnostic(tag,log)
            action('input-loss'+tag)
            time.sleep(1.7)
            for i in range(1,10):
                assert run(f'kill -0 {stage} && tail -25 stage.log|grep "^tick input "|tail -1')
                event('tap'+str(i))
                until(lambda:len(re.findall('^(response|miss) ',log(),re.M))>=i,6)
                time.sleep(.65)
            print("responses",len(re.findall('^response ',log(),re.M)))
        finally:
            event('exit')
            if viewer:
                try:viewer.wait(3)
                except sp.TimeoutExpired:viewer.terminate();viewer.wait(3)
            if pid and pid.isdigit():
                run(f'if [ "$(ps -p {pid} -o comm=)" = "./ProbeHost" ] && [ "$({listener})" = "{pid}" ]; then kill -TERM {pid}; fi')
            time.sleep(.4)
            sp.run(['scp','-q',f'{remote}:Library/Caches/SillFit7478/{tag}.log',str(h.name)],check=True)
            action('idle-end'+tag)
stage=run("pgrep -x Stage")
assert stage.isdigit() and 'Stage.app/Contents/MacOS/Stage' in run(f'ps -p {stage} -o comm=')
assert 'Sill Live 7478' in run('system_profiler SPDisplaysDataType')
for tag in tags:trial(tag)
