# HCI API Sniffer – Agent Rules

This directory is a self-contained tool for discovering backend REST API endpoints
on a Sangfor HCI Console by automating Chrome via the Chrome DevTools Protocol (CDP).

## CRITICAL: SSL / Certificate

The HCI Console at `https://172.28.25.1/` uses a **self-signed certificate**.
- **NEVER** use `Invoke-WebRequest`, `Test-NetConnection`, or `curl` to pre-check
  connectivity. These will always fail with "SSL certificate trust failure" even
  when the host is perfectly reachable.
- `api_sniffer.ps1` handles SSL internally via `TrustAllCertsPolicy` and
  `--ignore-certificate-errors` Chrome flag. Trust the script.

## CRITICAL: Working Directory

All paths in this project are **absolute**. Always use:
```
C:\Users\sangfor\api_sniffer\
```
Never use relative paths containing `api_sniffer-` (with a dash) — that directory
does not exist. The correct separator is `\`, not `-`.

## File Layout

| File | Purpose |
|---|---|
| `run.py` | **Main entry point.** Reads Excel, auto-routes each row, runs sniffer, writes back results. |
| `api_sniffer.ps1` | Low-level Chrome CDP sniffer. Called by `run.py`. |
| `route_map.json` | Keyword → URL/click parameter mapping table. Add new routes here. |
| `output\row_NNNN\` | Per-row screenshot (`page.png`) and captured API log (`apis.json`). |

## How to Run (Batch Excel Mode)

### Prerequisites
Python is managed via `uv` (already installed via Scoop). No manual pip install needed —
`uv run` automatically installs `openpyxl` on first run.

### Place the Excel file
Copy `actions2api.xlsx` into `C:\Users\sangfor\api_sniffer\`

### Run batch processing
```powershell
cd C:\Users\sangfor\api_sniffer
uv run run.py actions2api.xlsx
```

### Useful flags
```powershell
# Preview routing decisions without opening browser (fast check, run this first!)
uv run run.py actions2api.xlsx --dry-run

# Resume interrupted run (skip rows already having api values)
uv run run.py actions2api.xlsx --resume

# Process specific rows only (data row numbers, not Excel row numbers)
uv run run.py actions2api.xlsx --rows 1,2,5

# Custom column names
uv run run.py actions2api.xlsx --action-col "操作内容" --api-col "对应接口"
```

## How to Run (Single Operation Mode)

For one-off discovery without Excel:
```powershell
cd C:\Users\sangfor\api_sniffer
powershell -ExecutionPolicy Bypass -File api_sniffer.ps1 `
  -NavigateUrl   "https://172.28.25.1/#/mod-computer/index?tab=hci" `
  -ClickSelector "text:tem-win11, #vm-summary-menu-item-snap" `
  -SearchText    "" `
  -OutputJson    "output\test\apis.json" `
  -OutputPng     "output\test\page.png"
```

**Multi-step click**: `-ClickSelector` accepts **comma-separated** selectors executed
in order with a 10-second wait between each:
- `text:SomeText` – finds any visible element whose text matches
- `#css-id` – standard CSS selector
- Example: `"text:tem-win11, #vm-summary-menu-item-snap"` clicks the VM name first,
  waits 10s for the detail page to load, then clicks the Snapshots tab.

## How Routing Works

When `run.py` reads an action like:
> "在HCI前台打开模板虚拟机的快照详情页面"

It:
1. Scores every entry in `route_map.json` by keyword hits
2. Picks the highest-scoring route (e.g., `vm_snapshot`)
3. Substitutes `{vm_name}` by scanning the action text for known VM names
4. Calls `api_sniffer.ps1` with the resolved parameters

### Adding new routes
Edit `route_map.json` and add an entry:
```json
{
  "id": "my_new_route",
  "description": "human description",
  "keywords": ["keyword1", "关键词2"],
  "navigate_url": "https://172.28.25.1/#/your-route",
  "click_selector": "",
  "search_text": "",
  "vm_name_required": false,
  "filter_vapi_keywords": ["relevant", "api", "fragment"]
}
```

### Handling UNMATCHED rows
If a row comes back with `UNMATCHED: No route found`:
1. Read the action text carefully.
2. Identify the target page URL (check `menus_raw.json` in the old scratch folder if needed).
3. Add a new entry to `route_map.json`.
4. Re-run with `--resume` to skip already-processed rows.

## Credentials (defaults in api_sniffer.ps1)

| Parameter | Default |
|---|---|
| HCI URL | `https://172.28.25.1` |
| Username | `admin` |
| Password | `1q2w3e.comA` |

Override at runtime: `-HciBase`, `-HciUser`, `-HciPass`

## Known Issues

- **SPA redirect**: Some HCI pages redirect to the home dashboard when navigated
  to directly. Always navigate to the **list page** first and use `-ClickSelector`
  to soft-navigate into the detail page.
- **Context window**: Do NOT attempt to process 600 rows in a single agent session.
  Process in batches of 50–100 rows. Use `--resume` between batches.
- **Chrome crash**: If Chrome crashes mid-run, `run.py` will continue to the next row.
  Re-run with `--resume` to fill in the failed rows.
