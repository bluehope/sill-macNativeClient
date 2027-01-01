"""Check the completed campaign against the ordered list in evidence/order.txt."""
from pathlib import Path
import csv

def read(name):
    with Path('evidence',name+'.csv').open() as f:return list(csv.DictReader(f))

expected=Path('evidence/order.txt').read_text().split()
assert expected and len(expected)==len(set(expected))
resize=read('resize')
loss=read('loss')
assert {r['tag'] for r in resize+loss}==set(expected)
for tag in expected:
    viewer=Path('logs',tag+'-viewer.log').read_text().splitlines()
    host=Path('logs',tag+'-host.log').read_text().splitlines()
    assert any(line.startswith('sample ') and ' 5120 2880 ' in line for line in viewer),tag
    assert any(line.startswith('FitLab encoder ') and line.endswith(' 5120 2880') for line in host),tag
    assert not any(line.startswith(('retry ','locked ')) for line in viewer),tag
    if 'loss' in tag:
        pulses=[r for r in loss if r['tag']==tag]
        assert len(pulses)==9 and all(int(r['valid']) for r in pulses),tag
        assert sum(line.startswith('FitLab loseLast ') for line in host)==6,tag
        assert sum(line.startswith('FitLab loseKey ') for line in host)==3,tag
        for r in pulses:
            assert int(r['fast'])<={'normal':0,'last':1,'double':2}[r['kind']],r
    else:
        assert [r['direction'] for r in resize if r['tag']==tag]==['host','client'],tag
        assert not any(line.startswith('FitLab lose') for line in host),tag
print(len(expected),'sessions,',len(resize),'resize intervals,',len(loss),'marker inputs,',
      sum(not r['display_ms'] for r in loss),'timeouts')
print('Non-converged:',[(r['tag'],r['direction']) for r in resize if not int(r['correct'])])
