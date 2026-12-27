#!/usr/bin/env python3
"""Writes Tests/ContentEngineXLSXTests/Fixtures/cases.xlsx and the workbook of Examples/Workbook. All data is invented.

Needs openpyxl. The results are checked in, so neither the tests nor the example need this script.
"""
import datetime
import pathlib

import openpyxl

ROOT = pathlib.Path(__file__).resolve().parent.parent
CREATED = datetime.datetime(2026, 1, 1)


def write(path, sheets):
    book = openpyxl.Workbook()
    book.remove(book.active)
    book.properties.created = book.properties.modified = CREATED
    for name, rows in sheets.items():
        sheet = book.create_sheet(name)
        for number, row in rows.items():
            for column, value in enumerate(row, 1):
                sheet.cell(number, column).value = value
    return book, lambda: (path.parent.mkdir(parents=True, exist_ok=True), book.save(path))


def cases():
    head = ["name", "id", "price", "remark"]
    pen = ["Pen", "0017", 1.5, "in stock"]
    book, save = write(ROOT / "Tests/ContentEngineXLSXTests/Fixtures/cases.xlsx", {
        # The table starts in row 3; row 5 is blank except for a remark, row 6 is hidden, row 9 is far below.
        "Good": {1: ["Price list"], 3: head, 4: pen, 5: [None, None, None, "order more"], 6: ["Ink", "0018", 0.25, None],
                 9: ["Paper", "0019", None, None]},
        "Number as ID": {1: head, 2: pen, 3: ["Ink", 18, 2, None]},
        "Error value": {1: head, 2: ["Pen", "0017", "#N/A", None]},
        "Formula": {1: head, 2: ["Pen", "0017", "=1+1", None]},
        "Date": {1: head, 2: ["Pen", "0017", datetime.date(2026, 12, 26), None]},
        "Merged": {1: head, 2: pen, 3: [None, "0018", 2, None]},
        "Merged below": {1: head, 2: pen, 5: ["Prices without tax"]},
        "Twice": {1: ["id", "name", "id", "price"], 2: ["0017", "Pen", "0018", 1]},
        "Empty": {1: head},
    })
    book["Good"].row_dimensions[6].hidden = True
    book["Merged"].merge_cells("A2:A3")
    book["Merged below"].merge_cells("A5:C5")
    save()


def example():
    _, save = write(ROOT / "Examples/Workbook/project/authors.xlsx", {
        "Authors": {1: ["Slug", "Name", "Born", "Fee", "Internal remark"],
                    2: ["ann", "Ann Example", datetime.date(1980, 2, 29), 120.5, "prefers mail"],
                    3: ["bo", "Bo Sample", None, 99.9, None]},
        "Broken": {1: ["Slug", "Name", "Born", "Fee"],
                   2: ["ann", "Ann Example", datetime.date(1980, 2, 29), 120.5],
                   3: ["bo", "#N/A", None, 99.9]},
    })
    save()


cases()
example()
