# Packages in a freewrapped exe

Read this when the code has any `package require`. The exe resolves packages from its own wrap,
never from the machine's Tcl installation, so each package is either already inside freewrap,
wrapped by you, or missing at run time.

## 1. Is it already inside freewrap?

Checked with freewrapTCLSH 6.75 (win64); no wrapping and no `auto_path` change needed:

| Package | Version in the exe |
|---|---|
| Tcl | 8.6.13 |
| tcllib (json, json::write, csv, struct::*, fileutil, md5, sha1, base64, ...) | 1.21 (json 1.3.4, csv 0.8.1) |
| sqlite3 | 3.40.0 |
| twapi | 4.7.2 |
| Thread | 2.8.8 |
| itcl | 4.2.3 |
| tdbc, tdbc::mysql, tdbc::odbc, tdbc::postgres | 1.1.5 |
| dde, registry | built in (the manual says no `package require` is needed) |
| Tk, tklib, Tktable, winico | only in `freewrap.exe` (GUI) |

Not inside: **tdom**, BWidget, and every in-house package.

To check one package under the exe's exact runtime, copy `freewrapTCLSH.exe` to another name
(renamed, it runs scripts as a plain tclsh instead of wrapping them) and ask it:

```bat
copy C:\TCL\Tcl2EXE\win64\freewrapTCLSH.exe %TEMP%\fwtclsh.exe
echo puts [package require tdom] > %TEMP%\chk.tcl
%TEMP%\fwtclsh.exe %TEMP%\chk.tcl
```

Versions differ between runtimes. ASC 25.1's tclsh (8.6.5) has tcllib json 1.1.2 and sqlite3
3.11.0; the exe has json 1.3.4 and sqlite3 3.40.0. Code that runs under the development tclsh can
still behave differently in the exe; run the tests under both.

## 2. A pure-Tcl package that is not inside

Copy the package into the source tree and wrap all of its files:

```
src\
  main.tcl
  vendor\
    bomutil1.2\
      pkgIndex.tcl
      bomutil.tcl
```

In the entry script, before any `package require`, add **each package folder itself** to `auto_path`:

```tcl
set ::HERE [file dirname [info script]]
foreach d {bomutil1.2} {
    lappend ::auto_path [file join $::HERE vendor $d]
}
package require bomutil
```

Why each folder, not `vendor\`: Tcl's package search looks one level into the `auto_path` folders
with `glob`, and `glob` does not work inside the wrap. Adding `vendor\` works from source and fails
in the exe with `can't find package bomutil`. Naming the folders explicitly works in both. (So does
`::zvfs::list */vendor/*/pkgIndex.tcl`, but that command exists only in the exe.)

In `build.bat`, wrap every file under `vendor\` with a generated list (the template has these lines
commented out):

```bat
pushd src
set LIST=%TEMP%\%APP%_wrap_list.txt
dir /s /b /a-d vendor > "%LIST%"
"%FREEWRAP%" main.tcl core.tcl -f "%LIST%" -o ..\dist\%APP%.exe
```

The list holds full paths; full paths with spaces work, and the files land at the same `/zvfs`
place as if passed relatively.

## 3. A binary (.dll) package

From the freeWrap manual; not yet tried on this machine, so prove it with the exe before relying on it.

- The DLL must match the exe: 64-bit for `win64\freewrapTCLSH.exe`, built against Tcl 8.6 with
  stubs (`load` fails otherwise).
- **One DLL, no other DLLs or wrapped scripts it calls:** wrap the DLL and its `pkgIndex.tcl` like a
  pure-Tcl package (section 2); `package require` loads it from the wrap.
- **A DLL that depends on other DLLs in the wrap, or loads wrapped scripts itself:** Windows cannot
  load a dependency from `/zvfs`. Either edit the package's `pkgIndex.tcl` to load through
  `[zvfs::list */name.dll]` (the manual's Snack example), or unpack the DLLs to a real folder first
  with `::freewrap::unpack <wrapped path> <folder>` and `load` from there.
- **Simplest alternative:** do not wrap the binary package; ship its folder next to the exe and add
  it to `auto_path` from the exe's real location:
  ```tcl
  lappend ::auto_path [file join [file dirname [info nameofexecutable]] lib tdom0.9.4]
  ```
  The exe is then no longer a single file; say so in the deployment notes.
