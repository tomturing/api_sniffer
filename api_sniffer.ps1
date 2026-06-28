# ============================================================
# api_sniffer.ps1 - HCI Console API Discovery via Chrome CDP
# Usage:
#   powershell -ExecutionPolicy Bypass -File api_sniffer.ps1 `
#     -NavigateUrl "https://172.28.25.1/#/mod-setting/operation/index" `
#     -ClickSelector "text:Details" `
#     -SearchText "" `
#     -OutputJson "output\row_1\apis.json" `
#     -OutputPng  "output\row_1\page.png"
#
# -ClickSelector: comma-separated for multi-step clicks
#   e.g. "text:tem-win11, #vm-summary-menu-item-snap"
# ============================================================
param(
    [string]$NavigateUrl   = "https://172.28.25.1/#/mod-index/index",
    [string]$ClickSelector = "",
    [string]$SearchText    = "",
    [string]$OutputJson    = "output\apis.json",
    [string]$OutputPng     = "output\page.png",
    [string]$HciBase       = "https://172.28.25.1",
    [string]$HciUser       = "admin",
    [string]$HciPass       = "1q2w3e.comA",
    [int]$WaitAfterNav     = 12,
    [int]$WaitAfterClick   = 10
)

# ── SSL bypass (self-signed cert on HCI) ─────────────────────
Add-Type @"
using System.Net;
using System.Security.Cryptography.X509Certificates;
public class TrustAllCertsPolicy : ICertificatePolicy {
    public bool CheckValidationResult(ServicePoint srvPoint,
        X509Certificate certificate, WebRequest request, int certificateProblem)
    { return true; }
}
"@
[System.Net.ServicePointManager]::CertificatePolicy    = New-Object TrustAllCertsPolicy
[System.Net.ServicePointManager]::SecurityProtocol     = `
    [System.Net.SecurityProtocolType]::Tls12 -bor `
    [System.Net.SecurityProtocolType]::Tls11 -bor `
    [System.Net.SecurityProtocolType]::Tls
[System.Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }

# ── Ensure output directory exists ───────────────────────────
$outDir = Split-Path $OutputJson -Parent
if ($outDir -and -not (Test-Path $outDir)) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}

# ── Kill any running Chrome + clean profile ───────────────────
Write-Host "[sniffer] Killing chrome..."
Stop-Process -Name chrome -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2
$profileDir = "$PSScriptRoot\chrome_profile_cdp"
Remove-Item -Path $profileDir -Recurse -Force -ErrorAction SilentlyContinue

# ── Launch Chrome with remote debugging ──────────────────────
$chromePath = "C:\Program Files\Google\Chrome\Application\chrome.exe"
$chromeArgs = @(
    "--remote-debugging-port=9222",
    "--user-data-dir=$profileDir",
    "--ignore-certificate-errors",
    "--ignore-ssl-errors",
    "--no-first-run",
    "--no-default-browser-check",
    "--disable-background-networking",
    "--window-size=1600,900",
    "$HciBase/"
)
Write-Host "[sniffer] Starting Chrome and loading $HciBase/..."
Start-Process -FilePath $chromePath -ArgumentList $chromeArgs
Start-Sleep -Seconds 8

# ── CDP helper (Original Stable Sync Command) ─────────────────
function Send-CDPCommand {
    param($ws, [string]$method, [hashtable]$params = @{})
    $script:cdpId++
    $payload = @{
        id     = [int]$script:cdpId
        method = $method
        params = $params
    } | ConvertTo-Json -Depth 10
    $buffer = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $segment = [System.ArraySegment[byte]]::new($buffer)
    $sendTask = $ws.SendAsync($segment, [System.Net.WebSockets.WebSocketMessageType]::Text, $true, [System.Threading.CancellationToken]::None)
    $sendTask.Wait()
    
    $ms = New-Object System.IO.MemoryStream
    $receiveBuffer = New-Object byte[] 65536
    while ($true) {
        $segment = [System.ArraySegment[byte]]::new($receiveBuffer)
        $recTask = $ws.ReceiveAsync($segment, [System.Threading.CancellationToken]::None)
        $recTask.Wait()
        if ($recTask.Result.Count -eq 0) { break }
        $ms.Write($receiveBuffer, 0, $recTask.Result.Count)
        if ($recTask.Result.EndOfMessage) {
            $ms.Seek(0, [System.IO.SeekOrigin]::Begin) | Out-Null
            $reader = New-Object System.IO.StreamReader($ms)
            $respStr = $reader.ReadToEnd()
            $resp = $respStr | ConvertFrom-Json -ErrorAction SilentlyContinue
            if ($resp -and $resp.id -eq $script:cdpId) { return $resp }
            $ms = New-Object System.IO.MemoryStream
        }
    }
}

# ── Get debug target ─────────────────────────────────────────
$script:cdpId = 0
$targets = $null
for ($i = 0; $i -lt 10; $i++) {
    try {
        $targets = (Invoke-WebRequest "http://localhost:9222/json" -UseBasicParsing).Content | ConvertFrom-Json
        if ($targets) { break }
    } catch {}
    Start-Sleep -Seconds 1
}
if (-not $targets) { Write-Error "[sniffer] Chrome CDP not available."; exit 1 }

$target = $targets | Where-Object { $_.type -eq "page" } | Select-Object -First 1
Write-Host "[sniffer] Connecting to CDP target: $($target.id)"

$ws = New-Object System.Net.WebSockets.ClientWebSocket
$ws.ConnectAsync([uri]$target.webSocketDebuggerUrl, [System.Threading.CancellationToken]::None).Wait()
Send-CDPCommand $ws "Page.enable"     | Out-Null
Send-CDPCommand $ws "Runtime.enable"  | Out-Null
Send-CDPCommand $ws "Security.enable" | Out-Null
Send-CDPCommand $ws "Security.setIgnoreCertificateErrors" @{ ignore = $true } | Out-Null

# ── Register interceptor script to run on every new document load ──
$interceptorJs = @"
(() => {
    if (window.__api_hooked) return;
    window.__api_hooked = true;
    window.__api_logs = window.__api_logs || [];
    // XHR Hook
    const oOpen = XMLHttpRequest.prototype.open;
    const oSend = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function(m,u,...a){
        this.__e={type:'xhr',method:m,url:String(u),requestData:null,status:null,responseData:null};
        window.__api_logs.push(this.__e);
        return oOpen.apply(this,[m,u,...a]);
    };
    XMLHttpRequest.prototype.send = function(body,...a){
        if(this.__e){ this.__e.requestData=body;
          this.addEventListener('load',()=>{this.__e.status=this.status;this.__e.responseData=this.responseText;});
        }
        return oSend.apply(this,[body,...a]);
    };
    // Fetch Hook
    const oFetch = window.fetch;
    window.fetch = function(input,init){
        const url = typeof input==='string'?input:input.url;
        const method = (init&&init.method)||'GET';
        const body   = (init&&init.body)||null;
        const entry  = {type:'fetch',method,url:String(url),requestData:String(body||''),status:null,responseData:null};
        window.__api_logs.push(entry);
        return oFetch.apply(this,arguments).then(r=>{
            const clone=r.clone();
            clone.text().then(t=>{entry.status=r.status;entry.responseData=t;});
            return r;
        });
    };
})()
"@
Send-CDPCommand $ws "Page.addScriptToEvaluateOnNewDocument" @{ source = $interceptorJs } | Out-Null
# Evaluate immediately on the current active login page document
Send-CDPCommand $ws "Runtime.evaluate" @{ expression = $interceptorJs; returnByValue = $true } | Out-Null

# ── Login via direct DOM manipulation ─────────────────────────
Write-Host "[sniffer] Logging in..."
$loginJs = @"
(async () => {
    const sleep = ms => new Promise(res => setTimeout(res, ms));
    
    // 1. Wait for fields (up to 10s)
    let userEl = null, passEl = null, btn = null, checkbox = null;
    for (let i = 0; i < 20; i++) {
        userEl = document.querySelector('input[placeholder="Username"]') || document.querySelector('input[type="text"]');
        passEl = document.querySelector('input[placeholder="Password"]') || document.querySelector('input[type="password"]');
        btn = document.querySelector('.uedc-ppkg-login_product-submit') || document.querySelector('button[type="submit"]') || document.querySelector('button.el-button');
        checkbox = document.querySelector('input[type="checkbox"]');
        if (userEl && passEl && btn) break;
        await sleep(500);
    }

    if (!userEl || !passEl || !btn) {
        return "Failed to locate username, password or login button within 10s";
    }

    // 2. Set value penetrating framework bindings
    const setVal = (el, val) => {
        const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set;
        if (setter) {
            setter.call(el, val);
        } else {
            el.value = val;
        }
        el.dispatchEvent(new Event('input', { bubbles: true }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
    };

    setVal(userEl, '$HciUser');
    setVal(passEl, '$HciPass');

    // 3. Agree EULA
    if (checkbox) {
        checkbox.click();
        if (!checkbox.checked) {
            checkbox.checked = true;
            checkbox.dispatchEvent(new Event('change', { bubbles: true }));
        }
    }

    // 4. Click button
    await sleep(200);
    btn.click();

    // 5. Wait redirect
    for (let i = 0; i < 20; i++) {
        const h = window.location.hash;
        if (h && h !== '#/' && h !== '#/login' && !h.includes('login')) {
            return "Login success and redirected to: " + h;
        }
        await sleep(500);
    }
    return "Login script dispatched, redirect wait timeout";
})()
"@
$loginRes = Send-CDPCommand $ws "Runtime.evaluate" @{ expression = $loginJs; awaitPromise = $true; returnByValue = $true }
Write-Host "[sniffer] Login action result: $($loginRes.result.result.value)"
Start-Sleep -Seconds 8

# ── Bypass Welcome Guide Overlay if present ───────────────────
Write-Host "[sniffer] Checking for blocking Welcome Guide overlay..."
$bypassWelcomeJs = @"
(() => {
    // 1. Find and check 'Don't show this again' checkbox
    const labels = Array.from(document.querySelectorAll('label, span, div, p'));
    const donotShowLabel = labels.find(x => {
        const t = (x.textContent || '').trim().toLowerCase();
        return t.includes("don't show") || t.includes("不再提示") || t.includes("不再显示");
    });
    if (donotShowLabel) {
        donotShowLabel.click();
        const parent = donotShowLabel.parentElement;
        const cb = parent ? parent.querySelector('input[type="checkbox"]') : null;
        if (cb) {
            cb.checked = true;
            cb.dispatchEvent(new Event('change', { bubbles: true }));
        }
    }
    // 2. Find and click OK/Enter/Close button
    const clickables = Array.from(document.querySelectorAll('button, a, span, div, input'));
    const okBtn = clickables.find(x => {
        const t = (x.textContent || x.value || '').trim().toLowerCase();
        const isButton = x.tagName.toLowerCase() === 'button' || x.tagName.toLowerCase() === 'a' || x.className.includes('btn') || x.className.includes('button');
        return isButton && (t === 'ok' || t === 'confirm' || t === '确定' || t === '进入系统' || t === '进入' || t === 'close' || t === 'skip' || t === '跳过' || t.includes('close') || t.includes('skip'));
    });
    if (okBtn) {
        okBtn.click();
        return 'Clicked welcome bypass button: ' + okBtn.tagName + '(' + okBtn.textContent.trim() + ')';
    }
    return 'No blocking welcome guide found';
})()
"@
$welcomeBypassRes = Send-CDPCommand $ws "Runtime.evaluate" @{ expression = $bypassWelcomeJs; returnByValue = $true }
Write-Host "[sniffer] Welcome Bypass Result: $($welcomeBypassRes.result.result.value)"
Start-Sleep -Seconds 3

# ── Navigate to target page (Force Hard Reload to guarantee clean doc state) ──
Write-Host "[sniffer] Navigating via hard reload to $NavigateUrl ..."
$navJs = @"
(() => {
    window.location.href = '$NavigateUrl';
    setTimeout(() => { window.location.reload(); }, 100);
    return 'hard_reload_dispatched';
})()
"@
Send-CDPCommand $ws "Runtime.evaluate" @{ expression = $navJs; returnByValue = $true } | Out-Null
Start-Sleep -Seconds $WaitAfterNav

# ── Search (optional) ─────────────────────────────────────────
if ($SearchText) {
    Write-Host "[sniffer] Searching for '$SearchText'..."
    $searchJs = @"
    (() => {
        const input = document.querySelector('input[placeholder*="Object"]') ||
                      document.querySelector('input[placeholder*="对象"]') ||
                      document.querySelector('input[placeholder*="Search"]') ||
                      document.querySelector('input[placeholder*="搜索"]') ||
                      document.querySelector('.sf-search__trigger-input') ||
                      document.querySelector('input[type="text"]');
        if (!input) return 'Search input not found';
        input.value = '$SearchText';
        input.dispatchEvent(new Event('input', {bubbles:true}));
        input.dispatchEvent(new KeyboardEvent('keydown',{bubbles:true,cancelable:true,keyCode:13,key:'Enter'}));
        input.dispatchEvent(new KeyboardEvent('keyup',  {bubbles:true,cancelable:true,keyCode:13,key:'Enter'}));
        return 'Search entered: $SearchText';
    })()
"@
    $searchRes = Send-CDPCommand $ws "Runtime.evaluate" @{ expression = $searchJs; returnByValue = $true }
    Write-Host "[sniffer] Search result: $($searchRes.result.result.value)"
    Start-Sleep -Seconds 8
}

# ── Click selectors (multi-step, comma-separated) ────────────
if ($ClickSelector) {
    $selectors = $ClickSelector -split ","
    $stepIdx   = 0
    foreach ($sel in $selectors) {
        $trimmed = $sel.Trim()
        if (-not $trimmed) { continue }
        $stepIdx++
        Write-Host "[sniffer] Click step $stepIdx : '$trimmed'"
        $clickJs = @"
        (() => {
            let el = null;
            const selector = '$($trimmed -replace "'","\'")';
            if (selector.startsWith('text:')) {
                const txt = selector.substring(5).trim();
                const parts = txt.split('|').map(x => x.trim()).filter(Boolean);
                const all = Array.from(document.querySelectorAll('*'));
                // Priority 1: Interactive elements (a, button, option)
                el = all.find(x => {
                    const tag = x.tagName.toLowerCase();
                    const cName = (typeof x.className === 'string') ? x.className : ((x.className && typeof x.className.baseVal === 'string') ? x.className.baseVal : '');
                    const isClickable = (tag === 'a' || tag === 'button' || x.getAttribute('role') === 'button' || cName.includes('btn') || cName.includes('link'));
                    const t = (x.textContent || x.innerText || '').trim();
                    return isClickable && parts.some(p => t === p || t.includes(p)) && x.offsetParent !== null;
                });
                // Priority 2: Generic containers
                if (!el) {
                    el = all.find(x => {
                        if (x.children.length > 2) return false;
                        const t = (x.textContent || x.innerText || '').trim();
                        return parts.some(p => t === p || t.includes(p)) && x.offsetParent !== null;
                    });
                }
            } else {
                el = document.querySelector(selector);
            }
            if (el) { el.click(); return 'clicked:' + el.tagName + '(' + (el.id || el.className) + ')'; }
            return 'not_found:' + selector;
        })()
"@
        $r = Send-CDPCommand $ws "Runtime.evaluate" @{ expression = $clickJs; returnByValue = $true }
        Write-Host "[sniffer] Result: $($r.result.result.value)"
        Start-Sleep -Seconds $WaitAfterClick
    }
}

# ── Screenshot ───────────────────────────────────────────────
$scrRes = Send-CDPCommand $ws "Page.captureScreenshot" @{ format = "png" }
if ($scrRes.result -and $scrRes.result.data) {
    $bytes = [System.Convert]::FromBase64String($scrRes.result.data)
    [System.IO.File]::WriteAllBytes($OutputPng, $bytes)
    Write-Host "[sniffer] Screenshot saved: $OutputPng"
}

# ── Dump intercepted API logs from page variables ─────────────
Write-Host "[sniffer] Dumping captured API logs..."
Start-Sleep -Seconds 2
$logsJs  = "JSON.stringify(window.__api_logs || [])"
$logsRes = Send-CDPCommand $ws "Runtime.evaluate" @{ expression = $logsJs; returnByValue = $true }
$rawLogs = $logsRes.result.result.value

if ([string]::IsNullOrWhiteSpace($rawLogs) -or $rawLogs -eq "null") {
    Write-Host "[sniffer] WARNING: No API logs captured."
    $rawLogs = "[]"
}

$allLogs = $rawLogs | ConvertFrom-Json
$vapiLogs = $allLogs | Where-Object { $_.url -like "*/vapi/*" -or $_.url -like "*/vapimain/*" -or $_.url -like "*/extjs/*" }

# Deduplicate by URL (keeps first method+url)
$uniqueLogs = New-Object System.Collections.Generic.List[PSCustomObject]
$seenUrls = @{}
foreach ($log in $vapiLogs) {
    $key = "$($log.method) $($log.url.Split('?')[0])"
    if (-not $seenUrls.ContainsKey($key)) {
        $seenUrls[$key] = $true
        $uniqueLogs.Add($log)
    }
}

$jsonStr = $uniqueLogs | ConvertTo-Json -Depth 10
[System.IO.File]::WriteAllText($OutputJson, $jsonStr, [System.Text.Encoding]::UTF8)

Write-Host "[sniffer] API logs saved: $OutputJson ($($uniqueLogs.Count) unique vapi calls)"

# ── Done ──────────────────────────────────────────────────────
$ws.Dispose()
Write-Host "[sniffer] Done."
