# ``ContentEngineXLSX``

Turn tables of an Excel workbook into records, and refuse what is not clear.

## Overview

An ``XLSXContentSource`` reads the declared tables of one `.xlsx` file. Every record leads back to its sheet and row.

```swift
let source = XLSXContentSource(id: "excel", workbook: workbookURL, tables: [
    SheetTable(file: "records/authors.json", sheet: "Authors", columns: [
        SheetColumn("Slug", as: "slug", .text),
        SheetColumn("Born", as: "born", .date, ifBlank: .omit),
        SheetColumn("Fee", as: "fee", .roundedNumber),
    ]),
])
```

| In the sheet | Result |
|---|---|
| `0017` typed as a number | refused in a `.text` column, because the file only contains `17` |
| `68.4`, stored by Excel as `68.400000000000006` | `.number` keeps the stored digits, `.roundedNumber` gives `68.4` |
| Date | `.date` gives ISO 8601 text such as `2026-12-26` |
| Formula | refused, unless the column accepts formulas; then the stored result counts |
| Error value such as `#N/A`, merged cells | refused |
| Column that is not declared | ignored |
| Row in which every declared column is blank | no record |

Tables are found by the name of their sheet and their headers, not as Excel tables, because Apple Numbers drops those when
it exports. Numbers also turns `#N/A` into the number 0, which the engine cannot notice.

On Linux this product needs `zlib1g-dev`.

## Topics

### Reading tables

- ``XLSXContentSource``
- ``SheetTable``
- ``SheetColumn``
