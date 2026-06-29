param (
    [string]$Username = "admin",
    [string]$Password = "1q2w3e.comA",
    [string]$HciUrl = "https://172.28.25.1/",
    [string]$NavigateUrl = "https://172.28.25.1/#/mod-computer/index?id=&name=&stype=&status=&active_grp_path=&group_type=&tab=hci",
    [string]$SearchText = "",
    [string]$ClickSelector = "",
    [string]$OutputJson = "C:\Users\sangfor\.gemini\antigravity-ide\scratch\captured_apis.json",
    [string]$OutputPng = "C:\Users\sangfor\.gemini\antigravity-ide\scratch\captured_page.png"
)

# Setup certificate validation policy
add-type @"
    using System.Net;
    using System.Security.Cryptography.X509Certificates;
    public class TrustAllCertsPolicy : ICertificatePolicy {
        public bool CheckValidationResult(
            ServicePoint srvPoint, X509Certificate certificate,
            WebRequest request, int certificateProblem) {
            return true;
        }
    }
"@
[System.Net.ServicePointManager]::CertificatePolicy = New-Object TrustAllCertsPolicy
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 -bor [System.Net.SecurityProtocolType]::Tls11 -bor [System.Net.SecurityProtocolType]::Tls

# Global ID counter for CDP
$global:cdpId = 1

function Connect-WebSocket($url) {
    $ws = New-Object System.Net.WebSockets.ClientWebSocket
    $cts = New-Object System.Threading.CancellationTokenSource
    $uri = New-Object System.Uri($url)
    $task = $ws.ConnectAsync($uri, $cts.Token)
    $task.Wait()
    return @{ ws = $ws; cts = $cts; url = $url }
}

function Send-CDPCommand($conn, $method, $params) {
    $id = $global:cdpId
    $global:cdpId++
    $payload = @{
        id = [int]$id
        method = $method
        params = $params
    } | ConvertTo-Json -Depth 10
    $buffer = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $segment = [System.ArraySegment[byte]]::new($buffer)
    $sendTask = $conn.ws.SendAsync($segment, [System.Net.WebSockets.WebSocketMessageType]::Text, $true, $conn.cts.Token)
    $sendTask.Wait()
    $ms = New-Object System.IO.MemoryStream
    $receiveBuffer = New-Object byte[] 65536
    while ($true) {
        $segment = [System.ArraySegment[byte]]::new($receiveBuffer)
        $recTask = $conn.ws.ReceiveAsync($segment, $conn.cts.Token)
        $recTask.Wait()
        if ($recTask.Result.Count -eq 0) { break }
        $ms.Write($receiveBuffer, 0, $recTask.Result.Count)
        if ($recTask.Result.EndOfMessage) {
            $ms.Seek(0, [System.IO.SeekOrigin]::Begin) | Out-Null
            $reader = New-Object System.IO.StreamReader($ms)
            $respStr = $reader.ReadToEnd()
            $resp = $respStr | ConvertFrom-Json -ErrorAction SilentlyContinue
            if ($resp -and $resp.id -eq $id) { return $resp }
            $ms = New-Object System.IO.MemoryStream
        }
    }
}

Write-Host "Killing Chrome..."
Stop-Process -Name chrome -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 1
Remove-Item -Path "C:\Users\sangfor\.gemini\antigravity-ide\scratch\chrome_profile_new" -Recurse -Force -ErrorAction SilentlyContinue

Write-Host "Launching Chrome..."
$chromePath = "C:\Program Files\Google\Chrome\Application\chrome.exe"
$chromeArgs = "--remote-debugging-port=9222 --ignore-certificate-errors --no-first-run --no-default-browser-check --user-data-dir=C:\Users\sangfor\.gemini\antigravity-ide\scratch\chrome_profile_new --start-maximized $HciUrl"
Start-Process $chromePath -ArgumentList $chromeArgs
Start-Sleep -Seconds 10

# Connect to tab
$targetsJson = Invoke-RestMethod -Uri http://127.0.0.1:9222/json
$pageTarget = $targetsJson | Where-Object { $_.type -eq "page" -and $_.url -notlike "chrome:*" -and $_.url -notlike "chrome-extension:*" } | Select-Object -First 1

if (!$pageTarget) {
    Write-Host "Error: No page target found!"
    exit
}

$mainConn = Connect-WebSocket $pageTarget.webSocketDebuggerUrl

# Login
$loginJs = @"
(() => {
    const userEl = document.querySelector('input[placeholder="Username"]');
    const passEl = document.querySelector('input[placeholder="Password"]');
    const btn = document.querySelector('.uedc-ppkg-login_product-submit');
    const inputs = Array.from(document.querySelectorAll('input'));
    const checkbox = inputs.find(i => i.type === 'checkbox');
    if (userEl) { userEl.value = '$Username'; userEl.dispatchEvent(new Event('input', { bubbles: true })); }
    if (passEl) { passEl.value = '$Password'; passEl.dispatchEvent(new Event('input', { bubbles: true })); }
    if (checkbox) {
        checkbox.click();
        if (!checkbox.checked) {
            checkbox.checked = true;
            checkbox.dispatchEvent(new Event('change', { bubbles: true }));
        }
    }
    setTimeout(() => { if (btn) { btn.click(); } }, 500);
})()
"@
Send-CDPCommand $mainConn "Runtime.evaluate" @{ expression = $loginJs } | Out-Null
Start-Sleep -Seconds 12

# Inject API Interceptor BEFORE navigation
Write-Host "Injecting API interceptor..."
$interceptorJs = @"
(() => {
    if (window.__api_logs) return "already hooked";
    window.__api_logs = [];
    
    const originalFetch = window.fetch;
    window.fetch = async function(...args) {
        const url = args[0];
        const options = args[1] || {};
        const logEntry = {
            type: 'fetch',
            method: options.method || 'GET',
            url: String(url),
            requestData: options.body || null,
            status: null,
            responseData: null
        };
        window.__api_logs.push(logEntry);
        try {
            const response = await originalFetch(...args);
            logEntry.status = response.status;
            const clone = response.clone();
            try {
                logEntry.responseData = await clone.text();
            } catch (e) {
                logEntry.responseData = "[error reading text]";
            }
            return response;
        } catch (error) {
            logEntry.responseData = "[error: " + error.message + "]";
            throw error;
        }
    };
    
    const originalOpen = XMLHttpRequest.prototype.open;
    const originalSend = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function(method, url, ...args) {
        this.__logEntry = {
            type: 'xhr',
            method: method,
            url: String(url),
            requestData: null,
            status: null,
            responseData: null
        };
        window.__api_logs.push(this.__logEntry);
        return originalOpen.apply(this, [method, url, ...args]);
    };
    XMLHttpRequest.prototype.send = function(body, ...args) {
        if (this.__logEntry) {
            this.__logEntry.requestData = body;
            this.addEventListener('load', () => {
                this.__logEntry.status = this.status;
                this.__logEntry.responseData = this.responseText;
            });
        }
        return originalSend.apply(this, [body, ...args]);
    };
    return "hooked";
})()
"@
$hookRes = Send-CDPCommand $mainConn "Runtime.evaluate" @{ expression = $interceptorJs; returnByValue = $true }

# Navigate to target page
Write-Host "Navigating to $NavigateUrl..."
Send-CDPCommand $mainConn "Page.navigate" @{ url = $NavigateUrl } | Out-Null
Start-Sleep -Seconds 12

# Action 1: Search Text
if ($SearchText) {
    Write-Host "Triggering search for text '$SearchText'..."
    $searchJs = @"
    (() => {
        const input = document.querySelector('input[placeholder*="Object"]') || 
                      document.querySelector('input[placeholder*="对象"]') || 
                      document.querySelector('input[placeholder*="Search"]') ||
                      document.querySelector('.sf-search__trigger-input') || 
                      document.querySelector('input[type="text"]');
        if (!input) return "Search input not found";
        
        input.value = "$SearchText";
        input.dispatchEvent(new Event('input', { bubbles: true }));
        
        // Dispatch Enter key event
        const enterDown = new KeyboardEvent('keydown', { bubbles: true, cancelable: true, keyCode: 13, key: 'Enter' });
        input.dispatchEvent(enterDown);
        const enterUp = new KeyboardEvent('keyup', { bubbles: true, cancelable: true, keyCode: 13, key: 'Enter' });
        input.dispatchEvent(enterUp);
        
        return "Search text entered successfully";
    })()
"@
    $searchRes = Send-CDPCommand $mainConn "Runtime.evaluate" @{ expression = $searchJs; returnByValue = $true }
    Write-Host "Search Result: $($searchRes.result.result.value)"
    Start-Sleep -Seconds 8
}

# Action 2: Click Element (Supports multiple comma-separated clicks)
if ($ClickSelector) {
    $selectors = $ClickSelector -split ","
    foreach ($sel in $selectors) {
        $trimmedSel = $sel.Trim()
        if ($trimmedSel) {
            Write-Host "Triggering click on selector/text '$trimmedSel'..."
            $clickJs = @"
            (() => {
                let el = null;
                const selector = "$trimmedSel";
                if (selector.startsWith('text:')) {
                    const txt = selector.substring(5).trim();
                    const elements = Array.from(document.querySelectorAll('*'));
                    el = elements.find(x => {
                        if (x.children.length > 2) return false;
                        const inner = (x.textContent || x.innerText || "").trim();
                        return (inner === txt || inner.includes(txt)) && x.offsetParent !== null;
                    });
                } else {
                    el = document.querySelector(selector);
                }
                
                if (el) {
                    el.click();
                    return "Element clicked successfully: " + (el.id || el.className || el.tagName);
                }
                return "Target element not found: " + selector;
            })()
"@
            $clickRes = Send-CDPCommand $mainConn "Runtime.evaluate" @{ expression = $clickJs; returnByValue = $true }
            Write-Host "Click Result: $($clickRes.result.result.value)"
            Start-Sleep -Seconds 10
        }
    }
}

# Take Screenshot
$screenRes = Send-CDPCommand $mainConn "Page.captureScreenshot" @{ format = "png" }
if ($screenRes.result -and $screenRes.result.data) {
    $bytes = [System.Convert]::FromBase64String($screenRes.result.data)
    [System.IO.File]::WriteAllBytes($OutputPng, $bytes)
    Write-Host "Screenshot saved to $OutputPng"
}

# Retrieve session cookies for raw API fetching
$cookiesRes = Send-CDPCommand $mainConn "Network.getCookies" @{}
$cookies = $cookiesRes.result.cookies
$cookieHeaderVal = ""
foreach ($cookie in $cookies) {
    $cookieHeaderVal += "$($cookie.name)=$($cookie.value); "
}

# Retrieve intercepted browser API logs
$logsRes = Send-CDPCommand $mainConn "Runtime.evaluate" @{ expression = "window.__api_logs"; returnByValue = $true }
$logs = $logsRes.result.result.value

# Close CDP Connection
$mainConn.ws.Dispose()

# Save final API logs list
$logs | ConvertTo-Json -Depth 10 | Out-File -FilePath $OutputJson -Encoding utf8
Write-Host "Captured API logs saved to $OutputJson"

# Helper check for GBK decoding of response data (in case Chinese is mangled)
Write-Host "Performing raw GBK backup decoding for intercepted API response bodies..."
$j = Get-Content $OutputJson -Raw | ConvertFrom-Json
$webClient = New-Object System.Net.WebClient
$webClient.Headers.Add("Cookie", $cookieHeaderVal)
$webClient.Headers.Add("Accept", "application/json")
[System.Net.ServicePointManager]::ServerCertificateValidationCallback = {$true}

# Loop and fetch raw response bytes to decode using CP936 (GBK) for any JSON API url
foreach ($log in $j) {
    if ($log.url -like "/vapi/*" -and $log.method -eq "GET") {
        try {
            $fullUrl = $log.url
            if ($fullUrl -notlike "http*") {
                $fullUrl = "$HciUrl$($fullUrl.TrimStart('/'))"
            }
            $rawBytes = $webClient.DownloadData($fullUrl)
            $gbkEncoding = [System.Text.Encoding]::GetEncoding(936)
            $decodedText = $gbkEncoding.GetString($rawBytes)
            
            # Update responseData with the correct GBK string
            $log.responseData = $decodedText
        } catch {
            # Skip on error
        }
    }
}
$j | ConvertTo-Json -Depth 10 | Out-File -FilePath $OutputJson -Encoding utf8
Write-Host "Final API logs list with GBK fix written successfully."
