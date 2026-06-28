#!/usr/bin/env python3
# /// script
# requires-python = ">=3.11"
# dependencies = ["openpyxl"]
# ///
"""
Analyze unmatched rows from dry-run output to identify missing route patterns.
Usage: uv run analyze_unmatched.py
"""
import sys, io, json, re
if sys.stdout.encoding and sys.stdout.encoding.lower() not in ('utf-8', 'utf8'):
    sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding='utf-8', errors='replace')

import openpyxl

# Load route_map
with open('route_map.json', encoding='utf-8') as f:
    route_map = json.load(f)

def match_route(text):
    text_lower = text.lower()
    best_score, best = 0, None
    for r in route_map:
        score = sum(1 for kw in r['keywords'] if kw.lower() in text_lower)
        if score > best_score:
            best_score, best = score, r
    return best if best_score > 0 else None

wb = openpyxl.load_workbook('actions2api.xlsx')
ws = wb.active

unmatched = []
for row_idx in range(2, ws.max_row + 1):
    action = str(ws.cell(row_idx, 1).value or '').strip()
    if not action or action == 'None':
        continue
    if match_route(action) is None:
        unmatched.append({'row': row_idx, 'action': action})

print(f"Total unmatched: {len(unmatched)} / {ws.max_row - 1}")
print()

# Extract distinguishing keywords from unmatched rows
from collections import Counter
words = Counter()
skip_common = {'在', '的', '是', '中', '查看', '确认', '以', '及', '和', '或',
               '该', '其', '为', '到', '时', '对', '从', '将', '进行', '操作',
               '是否', '命令', '路径', '关键', '信息', '详情', '页面', '控制台',
               '虚拟机', '主机', '系统', 'HCI', '前台', '管理', '记录'}
for row in unmatched:
    for seg in re.findall(r'[\u4e00-\u9fff\w]{2,8}', row['action']):
        if seg not in skip_common and not seg.isdigit():
            words[seg] += 1

print("=== Top distinctive keywords in UNMATCHED rows ===")
for word, count in words.most_common(40):
    print(f"  {count:3d}  {word}")

print()
print("=== Sample UNMATCHED actions ===")
for row in unmatched[:30]:
    print(f"  [Row {row['row']}] {row['action'][:120]}")

# Save full list
with open('output/unmatched_actions.json', 'w', encoding='utf-8') as f:
    json.dump(unmatched, f, ensure_ascii=False, indent=2)
print(f"\nFull list saved to output/unmatched_actions.json")
