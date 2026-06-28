import openpyxl
import json
from pathlib import Path
import re

wb = openpyxl.load_workbook('actions2api.xlsx')
ws = wb.active

with open('route_map.json', encoding='utf-8') as f:
    route_map = json.load(f)

api_col = 2
known_vms = ["tem-win11", "tem-ubu22", "tem-win10", "tem-centos", "template", "模板", "win11", "ubuntu", "centos"]

def parse_api_result(json_path: Path, route: dict) -> str:
    if not json_path.exists():
        return "ERROR: Sniffer produced no JSON logs"
    with open(json_path, encoding="utf-8-sig", errors="replace") as f:
        raw = f.read().strip()
    if not raw or raw == "null":
        return "No backend API calls captured"
    logs = json.loads(raw)
    
    filter_kws = route.get("filter_vapi_keywords", [])
    preferred = [
        e for e in logs
        if isinstance(e, dict) and any(kw in e.get("url", "").lower() for kw in filter_kws)
    ] if filter_kws else logs
    target_logs = preferred if preferred else logs

    seen = set()
    unique_entries = []
    for e in target_logs:
        if not isinstance(e, dict):
            continue
        url = e.get("url", "")
        base_url = url.split("?")[0]
        if base_url not in seen:
            seen.add(base_url)
            unique_entries.append(e)

    lines = []
    for e in unique_entries[:3]:
        method = e.get("method", "GET").upper()
        url = e.get("url", "")
        path = url
        try:
            from urllib.parse import urlparse
            p = urlparse(url)
            path = p.path + (("?" + p.query) if p.query else "")
        except Exception:
            pass
        path = re.sub(r'/\d{9,15}\b', '/{vmid}', path)
        path = re.sub(r'vmid=\d{9,15}\b', 'vmid={vmid}', path)
        for vm in known_vms:
            path = re.sub(rf'\b{vm}\b', '{vm_name}', path, flags=re.IGNORECASE)
        lines.append(f"{method} {path}")
    return "\n".join(lines) if lines else "No matching backend APIs found"

def match_route(action_text: str):
    text_lower = action_text.lower()
    best_score = 0
    best_route = None
    for route in route_map:
        score = sum(1 for kw in route["keywords"] if kw.lower() in text_lower)
        if score > best_score:
            best_score = score
            best_route = route
    return best_route

fixed = 0
for r in range(2, ws.max_row + 1):
    val = ws.cell(r, api_col).value
    if val and 'ERROR' in val:
        action = ws.cell(r, 1).value
        route = match_route(action)
        if route:
            json_path = Path(f"output/route_{route['id']}/apis.json")
            if json_path.exists():
                new_val = parse_api_result(json_path, route)
                ws.cell(r, api_col).value = new_val
                print(f"Fixed Row {r:3d} to:\n{new_val}\n")
                fixed += 1

if fixed > 0:
    wb.save('actions2api.xlsx')
    print(f"Successfully fixed and saved {fixed} error rows.")
else:
    print("No rows fixed.")
