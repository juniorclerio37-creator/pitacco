"""Windows-only visual overlay; preserve establishment identity and operational logic."""
from pathlib import Path
p=Path('web/src.jsx')
s=p.read_text(encoding='utf-8')
assert "import './windows-brand-compact.css';" not in s
p.write_text("import './windows-brand-compact.css';\n"+s,encoding='utf-8')
# Generate the native icon at packaging time, not in the shared merchant UI.

# Reuse the existing authenticated, tenant-guarded local spooler read.
p=Path('web/Operations.jsx')
s=p.read_text(encoding='utf-8')
anchor="const local=await invoke('list_jobs');if(stopped)return;setJobs(local.filter(j=>j.store_id===storeId));"
assert s.count(anchor)==1,'Guarded local queue anchor changed'
s=s.replace(anchor,anchor+"""
    publishWindowsQueueHealth(storeId,local.filter(j=>j.store_id===storeId));
""",1)
anchor="}catch(e){if(!stopped)setError('Fila local: '+String(e))}finally{running=false}"
assert s.count(anchor)==1,'Local queue error anchor changed'
s=s.replace(anchor,"}catch(e){if(!stopped){publishWindowsQueueHealth(storeId,null);setError('Fila local: '+String(e))}}finally{running=false}",1)
p.write_text("import {publishWindowsQueueHealth} from './windowsQueueHealth.mjs';\n"+s,encoding='utf-8')
