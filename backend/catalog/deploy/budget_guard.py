"""Conservative local cost/egress guard, not a replacement for delayed cloud billing.

Reserves $19/month (including $1 for bounded Gemini review) for VM, disk and IPv4; values outbound traffic at $0.25/GiB.
At $23 estimated (leaving $2 headroom), pauses work and shuts down the VM.
The disk remains billed while stopped. Root-owned state survives restarts.
"""
from datetime import datetime, timezone
import json
from pathlib import Path
import subprocess

state_path = Path('/var/lib/dressed/budget.json')
month = datetime.now(timezone.utc).strftime('%Y-%m')
current = sum(int(p.read_text()) for p in Path('/sys/class/net').glob('*/statistics/tx_bytes') if '/lo/' not in str(p))
boot = Path('/proc/sys/kernel/random/boot_id').read_text().strip()
state = json.loads(state_path.read_text()) if state_path.exists() else {}
if state.get('month') != month:
    state = {'month': month, 'bytes': 0, 'last': current, 'boot': boot}
state['bytes'] += max(0, current - state['last']) if state.get('boot') == boot else current
state.update(last=current, boot=boot, estimatedUSD=round(19 + state['bytes'] / 1024**3 * .25, 4), limitUSD=25)
temporary = state_path.with_suffix('.tmp')
temporary.write_text(json.dumps(state))
temporary.replace(state_path)
if state['estimatedUSD'] >= 23:
    Path('/var/lib/dressed/paused').write_text('Conservative monthly cost limit reached. Review billing before restarting.\n')
    subprocess.run(['systemctl', 'stop', 'dressed-worker.timer', 'dressed-worker.service', 'dressed-admin.service', 'caddy'], check=False)
    subprocess.run(['shutdown', '-h', 'now'], check=True)
