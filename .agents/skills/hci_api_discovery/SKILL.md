---
name: hci_api_discovery
description: Automatically discover backend API endpoints and payloads for Sangfor HCI Console pages and user operations.
---
# HCI API Discovery Playbook

This skill automates the discovery of backend REST APIs on the Sangfor HCI Console. It uses a Chrome DevTools Protocol (CDP) controller script to login, navigate to the target SPA page, execute search/click actions, and intercept network traffic.

## Setup Requirements
1. Running on Windows OS.
2. Google Chrome installed at `C:\Program Files\Google\Chrome\Application\chrome.exe`.
3. Connectivity to target console (default: `https://172.28.25.1/`).

## ⚠️ Critical: SSL Certificate Handling (Self-Signed Cert)

**The Sangfor HCI Console uses a self-signed SSL certificate.** This causes `.NET`-based PowerShell commands
(`Invoke-WebRequest`, `Invoke-RestMethod`, `Test-NetConnection`) to fail with:

> "SSL certificate trust failure, could not establish secure channel"

### Why this happens
PowerShell's networking layer uses `.NET`'s `HttpClient` / `WebRequest` stack, which validates SSL certificates
against the OS trusted root store. A self-signed internal cert is not in that store, so the connection is
rejected before any data is exchanged.

### How api_sniffer.ps1 solves this
The script injects a custom C# `ICertificatePolicy` class at startup that **unconditionally returns `true`**
for all certificate validations, effectively bypassing SSL verification for the current PowerShell session:

```powershell
add-type @"
    using System.Net;
    using System.Security.Cryptography.X509Certificates;
    public class TrustAllCertsPolicy : ICertificatePolicy {
        public bool CheckValidationResult(...) { return true; }
    }
"@
[System.Net.ServicePointManager]::CertificatePolicy = New-Object TrustAllCertsPolicy
[System.Net.ServicePointManager]::SecurityProtocol = Tls12 -bor Tls11 -bor Tls
[System.Net.ServicePointManager]::ServerCertificateValidationCallback = {$true}
```

### IMPORTANT for AI Agents running environment checks
**DO NOT use `Invoke-WebRequest` or `Test-NetConnection` to pre-check connectivity to the HCI console.**
These commands run before the TrustAllCertsPolicy is applied and will always report failure on self-signed certs,
even when the host is reachable.

Instead, **trust that `api_sniffer.ps1` handles SSL internally** — Chrome itself uses `--ignore-certificate-errors`
flag, and the PowerShell WebClient uses the patched certificate policy. Connectivity is considered valid if
Chrome starts and reaches the login page (visible in the output screenshot).

## How to execute API discovery for a table item

When a user asks you to find the backend API for a series of console operations listed in a table:

### Step 1: Analyze the Row Description
For each row in the table:
- Identify the target page route (e.g. `HCI控制台 - 任务列表` maps to route `#/mod-setting/operation/index`).
- Identify the search keyword if any (e.g. searching for "CPU").
- Identify the element to click if any (e.g. the snapshots tab or details button).

### Step 2: Formulate the Script Parameters
Determine the appropriate arguments for the sniffer script `api_sniffer.ps1`:
- `-NavigateUrl`: The target route URL on the console (e.g., `https://172.28.25.1/#/mod-computer/index?tab=hci` for the VM list).
- `-SearchText` (Optional): Key in the exact search word to filter results (e.g., "tem-win11").
- `-ClickSelector` (Optional): A **comma-separated list** of CSS selectors or text matches (prefixed with `text:`) executed sequentially with a 10s delay. 
  - *Example for VM details snap*: Use `text:tem-win11, #vm-summary-menu-item-snap` (first clicks the VM link `tem-win11` in the grid to soft-navigate to VM details summary page, then clicks the `Snapshots` tab).
- `-OutputJson`: Set to a temporary path like `C:\Users\sangfor\.gemini\antigravity-ide\scratch\temp_output.json`.
- `-OutputPng`: Set to a temporary path like `C:\Users\sangfor\.gemini\antigravity-ide\scratch\temp_output.png`.

### Step 3: Run the Sniffer Command
Invoke the PowerShell sniffer script. For example:
```powershell
powershell -ExecutionPolicy Bypass -File .agents/skills/hci_api_discovery/scripts/api_sniffer.ps1 -NavigateUrl "https://172.28.25.1/#/mod-setting/log-alert/index?tab=alert" -SearchText "temperature" -OutputJson "C:\Users\sangfor\.gemini\antigravity-ide\scratch\temp_output.json" -OutputPng "C:\Users\sangfor\.gemini\antigravity-ide\scratch\temp_output.png"
```

### Step 4: Parse Results & Map to Table
1. Open the output JSON file.
2. Look for the API calls that match the operation. (Filter by URLs containing `/vapi/`).
3. Check the response body:
   - Identify the exact keys that return the target fields (e.g., alert description, status, thresholds).
4. Update the user's table by filling in the "对应接口" (Corresponding API) column with:
   - Request Method (e.g., `GET` / `POST`)
   - Endpoint path (e.g., `/vapi/extjs/log/alert/all`)
   - Crucial query parameters or payload keys.
   - Response validation rules.
5. If requested, provide a summary of the screenshot to confirm you reached the correct UI screen.
