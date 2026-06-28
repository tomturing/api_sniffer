#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# /// script
# requires-python = ">=3.11"
# dependencies = ["openpyxl"]
# ///
import sys, io
# Fix Windows GBK console encoding
if sys.stdout.encoding and sys.stdout.encoding.lower() not in ('utf-8', 'utf8'):
    sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding='utf-8', errors='replace')
    sys.stderr = io.TextIOWrapper(sys.stderr.buffer, encoding='utf-8', errors='replace')

"""
run.py - Aggregated Route Sniffer & Excel Filler
================================================
Steps:
  1. Matches each Excel action to a route_map.json ID.
  2. Aggregates rows by route ID.
  3. Bypasses browser run for non-UI (CLI / manual) rows (immediately marks them).
  4. Runs the browser sniffer EXACTLY ONCE per unique active UI route ID.
  5. Post-processes URLs to substitute actual VM IDs/names with standard placeholders:
     e.g., '/vapi/json/vapimain/vm/6983136676039/snapshots' -> 'GET /vapi/json/vapimain/vm/{vmid}/snapshots'
  6. Fills the general API result to all rows associated with that route.
"""

import argparse
import json
import os
import re
import subprocess
import time
from pathlib import Path

try:
    import openpyxl
except ImportError:
    print("[ERROR] Missing dependency: openpyxl")
    sys.exit(1)

# ── Paths ─────────────────────────────────────────────────────
SCRIPT_DIR     = Path(__file__).parent.resolve()
SNIFFER_PS1    = SCRIPT_DIR / "api_sniffer.ps1"
ROUTE_MAP_JSON = SCRIPT_DIR / "route_map.json"
OUTPUT_DIR     = SCRIPT_DIR / "output"

KNOWN_VM_NAMES = ["tem-win11", "tem-ubu22", "tem-win10", "tem-centos", "template", "模板", "win11", "ubuntu", "centos"]

def load_route_map():
    with open(ROUTE_MAP_JSON, encoding="utf-8") as f:
        return json.load(f)

def match_route(action_text: str, route_map: list) -> dict | None:
    text_lower = action_text.lower()
    best_score = 0
    best_route = None
    for route in route_map:
        score = sum(1 for kw in route["keywords"] if kw.lower() in text_lower)
        if score > best_score:
            best_score = score
            best_route = route
    return best_route if best_score > 0 else None

def extract_vm_name(action_text: str) -> str:
    for vm in KNOWN_VM_NAMES:
        if vm.lower() in action_text.lower():
            return vm
    m = re.search(r'\b(tem[-_]\w+|vm[-_]\w+)\b', action_text, re.IGNORECASE)
    if m:
        return m.group(1)
    m = re.search(r'[「『"\'《【]([^」』"\'》】]{1,30})[」』"\'》】]', action_text)
    if m:
        return m.group(1)
    return "tem-win11"

def extract_search_keyword(action_text: str, route: dict) -> str:
    if route.get("search_text"):
        return route["search_text"]
    m = re.search(r'[「"\'《【]([^」"\'》】]{1,20})[」"\'》】]', action_text)
    if m:
        return m.group(1)
    return ""

def resolve_params(action_text: str, route: dict) -> dict:
    vm_name = extract_vm_name(action_text)
    search_text = extract_search_keyword(action_text, route)
    navigate_url = route["navigate_url"]
    click_selector = route.get("click_selector", "")

    if "{vm_name}" in click_selector:
        click_selector = click_selector.replace("{vm_name}", vm_name)
    if "{keyword}" in search_text:
        search_text = search_text.replace("{keyword}", vm_name)

    return {
        "navigate_url": navigate_url,
        "click_selector": click_selector,
        "search_text": search_text,
        "vm_name": vm_name,
        "route_id": route["id"],
    }

def run_sniffer(params: dict, route_id: str) -> Path:
    route_dir = OUTPUT_DIR / f"route_{route_id}"
    route_dir.mkdir(parents=True, exist_ok=True)
    json_out = route_dir / "apis.json"
    png_out  = route_dir / "page.png"

    cmd = [
        "powershell", "-ExecutionPolicy", "Bypass",
        "-File", str(SNIFFER_PS1),
        "-NavigateUrl",   params["navigate_url"],
        "-ClickSelector", params["click_selector"],
        "-SearchText",    params["search_text"],
        "-OutputJson",    str(json_out),
        "-OutputPng",     str(png_out),
    ]
    print(f"  [sniffer] Running: powershell -File api_sniffer.ps1 -NavigateUrl '{params['navigate_url']}' -ClickSelector '{params['click_selector']}' -SearchText '{params['search_text']}'")
    try:
        result = subprocess.run(
            cmd, capture_output=True, text=True, timeout=180,
            encoding="utf-8", errors="replace"
        )
        if result.returncode != 0:
            print(f"  [sniffer WARN] stderr: {result.stderr[-400:]}")
    except subprocess.TimeoutExpired:
        print(f"  [sniffer WARN] Timeout after 180s")
    return json_out

def parse_api_result(json_path: Path, route: dict) -> str:
    """Parses captured JSON and normalizes specific identifiers to standard placeholders."""
    if not json_path.exists():
        return "ERROR: Sniffer produced no JSON logs"

    try:
        with open(json_path, encoding="utf-8-sig", errors="replace") as f:
            raw = f.read().strip()
        if not raw or raw == "null":
            return "No backend API calls captured"
        logs = json.loads(raw)
    except Exception as e:
        raise ValueError(f"Failed to parse sniffer JSON logs: {e}")

    if not logs:
        return "No backend API calls captured"

    filter_kws = route.get("filter_vapi_keywords", [])
    if filter_kws:
        target_logs = [
            e for e in logs
            if isinstance(e, dict) and any(kw in e.get("url", "").lower() for kw in filter_kws)
        ]
    else:
        target_logs = logs

    # Deduplicate URLs
    seen = set()
    unique_entries = []
    for e in target_logs:
        if not isinstance(e, dict):
            continue
        url = e.get("url", "")
        # Remove query params for deduplication
        base_url = url.split("?")[0]
        if base_url not in seen:
            seen.add(base_url)
            unique_entries.append(e)

    lines = []
    for e in unique_entries[:10]: # keep top 10 clean APIs
        method = e.get("method", "GET").upper()
        url = e.get("url", "")
        
        # Get request path only (remove domain/schema)
        try:
            from urllib.parse import urlparse
            p = urlparse(url)
            path = p.path + (("?" + p.query) if p.query else "")
        except Exception:
            path = url

        # Normalise standard identifiers into placeholders
        # 1. Replace VMID (9 to 15 digits) with {vmid}
        path = re.sub(r'/\d{9,15}\b', '/{vmid}', path)
        path = re.sub(r'vmid=\d{9,15}\b', 'vmid={vmid}', path)
        # 2. Replace known VM names with {vm_name}
        for vm in KNOWN_VM_NAMES:
            path = re.sub(rf'\b{vm}\b', '{vm_name}', path, flags=re.IGNORECASE)

        lines.append(f"{method} {path}")

    return "\n".join(lines) if lines else "No matching backend APIs found"

def find_col(ws, header_name: str) -> int | None:
    for cell in ws[1]:
        if cell.value and header_name.lower() in str(cell.value).lower():
            return cell.column
    return None

def main():
    parser = argparse.ArgumentParser(description="HCI Aggregated API Discovery script")
    parser.add_argument("excel", help="Path to actions2api.xlsx")
    parser.add_argument("--action-col", default="action")
    parser.add_argument("--api-col", default="api")
    parser.add_argument("--dry-run", action="store_true", help="Preview matched routes without browser automation")
    parser.add_argument("--resume", action="store_true", help="Skip routes that have already been filled in Excel")
    args = parser.parse_args()

    excel_path = Path(args.excel).resolve()
    if not excel_path.exists():
        print(f"[ERROR] Excel not found: {excel_path}")
        sys.exit(1)

    route_map = load_route_map()
    wb = openpyxl.load_workbook(excel_path)
    ws = wb.active

    action_col = find_col(ws, args.action_col)
    api_col = find_col(ws, args.api_col)
    if action_col is None:
        print(f"[ERROR] '{args.action_col}' column not found.")
        sys.exit(1)
    if api_col is None:
        api_col = ws.max_column + 1
        ws.cell(1, api_col).value = args.api_col

    # Auto-initialize API column for fresh runs (if not resuming or dry-running)
    if not args.resume and not args.dry_run:
        print("[info] Fresh run detected. Initializing all 'api' column cells to None...")
        for r in range(2, ws.max_row + 1):
            ws.cell(r, api_col).value = None
        wb.save(excel_path)

    # Step 1: Scan and map routes for all rows
    print("[info] Matching routes for all rows...")
    row_mappings = []
    unmatched_count = 0
    for r in range(2, ws.max_row + 1):
        action_text = str(ws.cell(r, action_col).value or "").strip()
        if not action_text or action_text == "None":
            continue
        route = match_route(action_text, route_map)
        if route:
            row_mappings.append({
                "row_idx": r,
                "action": action_text,
                "route": route,
                "is_skip": route["navigate_url"] == "__SKIP__"
            })
        else:
            row_mappings.append({
                "row_idx": r,
                "action": action_text,
                "route": None,
                "is_skip": False
            })
            unmatched_count += 1

    print(f"[info] Scanning completed. Total rows: {len(row_mappings)}. Unmatched rows: {unmatched_count}")

    # Handle unmatched rows immediately
    for row in row_mappings:
        if row["route"] is None:
            ws.cell(row["row_idx"], api_col).value = "ERROR: No matching route pattern"

    # Step 2: Handle SKIP routes immediately (Non-UI, CLI, manual, etc.)
    print("[info] Marking non-UI/skip rows...")
    for row in row_mappings:
        if row["is_skip"]:
            route = row["route"]
            ws.cell(row["row_idx"], api_col).value = f"[{route['id']}] {route['description']}"
    wb.save(excel_path)

    # Step 3: Aggregate active UI routes
    ui_rows = [r for r in row_mappings if r["route"] is not None and not r["is_skip"]]
    
    # Check what routes we actually need to sniff
    unique_ui_route_ids = sorted(list(set(r["route"]["id"] for r in ui_rows)))
    print(f"[info] Unique UI routes to sniff ({len(unique_ui_route_ids)}): {unique_ui_route_ids}")

    if args.dry_run:
        print("\n=== DRY RUN PREVIEW (No browser runs, original Excel untouched) ===")
        for r_id in unique_ui_route_ids:
            matching_rows = [r for r in ui_rows if r["route"]["id"] == r_id]
            sample_row = matching_rows[0]
            params = resolve_params(sample_row["action"], sample_row["route"])
            print(f"Route: {r_id} (Matches {len(matching_rows)} rows)")
            print(f"  Representative Action: '{sample_row['action'][:80]}...'")
            print(f"  Browser params: Navigate -> {params['navigate_url']} | Click -> {params['click_selector']} | Search -> {params['search_text']}")
        print("\nDry-run completed successfully. Excel file has NOT been modified.")
        return

    # Step 4: Run browser sniffer exactly ONCE per unique UI route ID
    route_api_cache = {}
    for idx, r_id in enumerate(unique_ui_route_ids, 1):
        matching_rows = [r for r in ui_rows if r["route"]["id"] == r_id]
        
        # Check if we can resume and skip this route entirely if all its cells are already filled
        if args.resume:
            all_filled = True
            for r in matching_rows:
                cell_val = ws.cell(r["row_idx"], api_col).value
                if cell_val is None or cell_val.startswith("ERROR") or cell_val.startswith("No"):
                    all_filled = False
                    break
            if all_filled:
                print(f"[{idx}/{len(unique_ui_route_ids)}] Route '{r_id}' already filled. Skipping browser run.")
                continue

        print(f"\n[{idx}/{len(unique_ui_route_ids)}] Sniffing Route '{r_id}' (Representative for {len(matching_rows)} rows)...")
        # Use the first row as the representative case to extract params
        representative_row = matching_rows[0]
        params = resolve_params(representative_row["action"], representative_row["route"])
        
        # Execute browser sniffer
        json_out = run_sniffer(params, r_id)
        try:
            api_result = parse_api_result(json_out, representative_row["route"])
            print(f"  Result parsed:\n{api_result}")
        except Exception as e:
            print(f"  [ERROR] Failed to parse sniffer output: {e}")
            api_result = f"ERROR: {e}"
        
        # Cache the result
        route_api_cache[r_id] = api_result

        # Step 5: Fill in all Excel rows associated with this route ID immediately and save
        print(f"  Filing result into {len(matching_rows)} rows...")
        for r in matching_rows:
            ws.cell(r["row_idx"], api_col).value = api_result
        wb.save(excel_path)

        # Brief cooldown between browser runs
        time.sleep(5)

    print("\n[SUCCESS] All rows processed and matched backend APIs filled in actions2api.xlsx.")

if __name__ == "__main__":
    main()
