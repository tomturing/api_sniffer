import json
from pathlib import Path

def dump_file(p):
    p = Path(p)
    if not p.exists():
        print(f"File not found: {p}")
        return
    with open(p, encoding="utf-8-sig") as f:
        logs = json.load(f)
    print(f"\n=== URLs for {p.parent.name} ===")
    for idx, e in enumerate(logs):
        url = e.get("url", "")
        method = e.get("method", "GET")
        print(f"[{idx:2d}] {method:6s} {url}")

dump_file("output/route_vm_summary/apis.json")
dump_file("output/route_task_detail_vm_start/apis.json")
dump_file("output/route_host_gpu/apis.json")
dump_file("output/route_task_list/apis.json")
