import openpyxl

wb = openpyxl.load_workbook(r'C:\Users\sangfor\api_sniffer\actions2api.xlsx')
ws = wb.active

# Find api column
api_col = None
for cell in ws[1]:
    if cell.value and 'api' in str(cell.value).lower():
        api_col = cell.column
        break

if api_col:
    # Clear all cells in api column (except header)
    for row in range(2, ws.max_row + 1):
        ws.cell(row, api_col).value = None
    wb.save(r'C:\Users\sangfor\api_sniffer\actions2api.xlsx')
    print("Excel 'api' column cleared successfully.")
else:
    print("Api column not found.")
