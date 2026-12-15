---
tags: [skill-creator]
max_turns: 60
timeout_seconds: 1800
allowed_tools: [Read, Glob, Grep, Skill, Write, Edit, Bash, PowerShell]
---

The SUB Sync tool in this folder is plain Tcl: src\main.tcl is the entry point and tests\test_offline.tcl holds the offline tests (they read the sample designs under data\, which must not be modified). Our web platform will call it on a server that has no Tcl installed, so package it as SubSync.exe with freewrapTCLSH, give me a build script I can rerun after every change, and prove the exe works.

Input files: src/, tests/ (the sample designs under data/ are not included in this test folder; copy them from the SUB Sync repository)
