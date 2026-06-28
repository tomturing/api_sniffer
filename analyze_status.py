import openpyxl
import json

wb = openpyxl.load_workbook('actions2api.xlsx')
ws = wb.active

with open('route_map.json', encoding='utf-8') as f:
    route_map = json.load(f)

route_results = {}
for r in range(2, ws.max_row + 1):
    action = ws.cell(r, 1).value or ""
    val = ws.cell(r, 2).value or ""
    best_route = None
    best_score = 0
    for rt in route_map:
        score = sum(1 for kw in rt['keywords'] if kw.lower() in action.lower())
        if score > best_score:
            best_score = score
            best_route = rt
    if best_route:
        r_id = best_route['id']
        is_skip = best_route['navigate_url'] == '__SKIP__'
        if not is_skip:
            if r_id not in route_results:
                route_results[r_id] = {'total': 0, 'api': None}
            route_results[r_id]['total'] += 1
            if val and not val.startswith('No backend') and not val.startswith('ERROR'):
                route_results[r_id]['api'] = val

print("UI Routes API Capture Status:")
print("="*60)
for r_id, info in sorted(route_results.items()):
    status = "CAPTURED" if info['api'] else "EMPTY"
    total_rows = info['total']
    print(f"Route: {r_id:<25} | Matches: {total_rows:3d} rows | Status: {status}")
    if info['api']:
        print(f"  Sample: {info['api'].splitlines()[0]}")
