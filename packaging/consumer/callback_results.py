"""Compare callback outcomes and event order across both profiles and bindings."""
import sys
from pathlib import Path
def entries(path):
    rows={}
    for line in path.read_text().splitlines():
        date,via,site,mode,detail=line[1:-1].split(',',4)
        key=(date,via,site)
        assert mode not in rows.setdefault(key,{})
        rows[key][mode]=detail
    assert len(rows)==18
    assert all(v.keys()=={'Success','Eager','Deferred'} for v in rows.values())
    assert set(rows)=={(date,via,site) for date in ['November2025','July2026'] for via in ['Stdio','Http']
             for site in ['BeforeSend','AcceptedInput','AfterTurn','AfterDecline','Release'] if via=='Http' or site!='Release'}
    return rows
cb=entries(Path(sys.argv[1]))
for (date,via,site),v in cb.items():
    assert v['Eager']==v['Deferred'],(date,via,site,v)
    if site=='BeforeSend':
        assert v['Eager']=='"raised","closed",["decide","checked"]'
    elif site=='AcceptedInput':
        assert 'PeerError (-32603)' in v['Eager'] and '"delivered"' not in v['Eager']
    elif site=='AfterTurn':
        assert v['Eager'].startswith('"raised","closed"') and v['Eager'].count('"decide"')==1
    elif site=='AfterDecline':
        assert '"sent"' not in v['Eager'] and v['Eager'].startswith('"raised","closed"')
    else:
        assert 'Quarantined ReleaseFailed Clean' in v['Eager']
    assert v['Success'].startswith('"Declined","Clean"') if site=='AfterDecline' else v['Success'].startswith('"success","Clean"')
