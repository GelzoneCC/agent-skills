---
tags: [skill-creator]
max_turns: 60
timeout_seconds: 1800
allowed_tools: [Read, Glob, Grep, Skill, Write, Edit, Bash, PowerShell]
---

Our web platform needs a small Tcl tool it can call on the server (no Tcl installed there): partcount.exe <bom.csv> <output folder>. It reads a BOM CSV (UTF-8, header RefDes,PartNumber,Description; descriptions can be Chinese and can contain commas inside quotes), writes a summary CSV with PartNumber,Description,Qty,RefDes into the output folder, and tells the platform how it went. Please write it and package it as partcount.exe with freewrap. A sample BOM is attached.

Input files: bom.csv
