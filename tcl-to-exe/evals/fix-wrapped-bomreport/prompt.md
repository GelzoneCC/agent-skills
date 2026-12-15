---
tags: [skill-creator]
max_turns: 60
timeout_seconds: 1800
allowed_tools: [Read, Glob, Grep, Skill, Write, Edit, Bash, PowerShell]
---

This Tcl tool (bomreport: main.tcl plus lib, vendor and scripts folders) works fine when I run tclsh main.tcl bom_sample.csv out from its folder. Please package it into bomreport.exe with freewrapTCLSH so colleagues can run it on machines without Tcl, from any folder.

Input files: bomreport/
