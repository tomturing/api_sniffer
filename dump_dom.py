import json
import subprocess
import time
import re
from websocket import create_connection  # use websocket-client

# We will start Chrome, connect via websocket, log in, wait for welcome, and dump the HTML / elements
import urllib.request
import json

time.sleep(1) # wait

try:
    res = urllib.request.urlopen("http://localhost:9222/json").read()
    targets = json.loads(res.decode('utf-8'))
except Exception as e:
    print(f"CDP not available: {e}")
    exit(1)

target = [t for t in targets if t['type'] == 'page'][0]
ws_url = target['webSocketDebuggerUrl']

ws = create_connection(ws_url)

def send_cmd(method, params={}):
    payload = json.dumps({"id": 1, "method": method, "params": params})
    ws.send(payload)
    res = json.loads(ws.recv())
    return res

# Run JS to dump DOM elements
dump_js = """
(() => {
    const elms = Array.from(document.querySelectorAll('a, button, input, label, span, div'));
    const details = elms.map(el => {
        const tag = el.tagName.toLowerCase();
        const text = (el.textContent || el.innerText || el.value || '').trim();
        const id = el.id || '';
        const cls = el.className || '';
        const visible = el.offsetParent !== null;
        return { tag, text, id, cls, visible };
    }).filter(x => x.text.length > 0 || x.tag === 'input');
    return JSON.stringify(details);
})()
"""

res = send_cmd("Runtime.evaluate", {"expression": dump_js, "returnByValue": True})
val = res.get('result', {}).get('result', {}).get('value', '[]')
elements = json.loads(val)

print("--- DOM ELEMENTS DUMP ---")
for idx, el in enumerate(elements):
    if el['visible'] or el['tag'] == 'input':
        print(f"[{idx:3d}] Tag: {el['tag']:6s} | Text: {el['text'][:50]:<50} | ID: {el['id']:15s} | Class: {el['cls'][:40]}")
ws.close()
