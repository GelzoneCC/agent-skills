---
name: tcl-to-exe
description: Package Tcl scripts into a standalone Windows .exe with freeWrap (freewrapTCLSH.exe, in C:\TCL\Tcl2EXE), so the tool runs on machines without Tcl. Covers multi-file tools, wrapping extra Tcl packages (tcllib, tdom, in-house pure-Tcl or .dll packages), a build.bat, testing the built exe, and headless command-line tools that a web platform, scheduler or another program calls (fixed arguments, one JSON result line, exit codes). Use this whenever the user wants to turn Tcl code into an exe, wrap or freewrap a .tcl, ship or deploy a Tcl tool, make a Tcl script callable as an API or from a server, or debug a wrapped Tcl exe that works from source but fails as an exe (package not found, file not found, garbled Chinese text, another program cannot read a file), even if they never say "freewrap". Also for 打包成exe, tcl轉exe, tcl转exe, 封裝成執行檔. Not for packaging Python (PyInstaller) or other languages.
---

# Tcl to exe with freeWrap

freeWrap turns Tcl source into one Windows exe that carries its own Tcl 8.6.13 and a set of common
packages, so it runs anywhere without an installed Tcl. Wrapping is one command; what goes wrong is
the code: a few things that work when you run `tclsh main.tcl` behave differently inside the exe.
This skill is the build, those differences, and how to prove the exe works. It was first worked out
on SubSync.exe, a headless tool a web platform calls on a server.

| Tool | Where | Use |
|---|---|---|
| `freewrapTCLSH.exe` | `C:\TCL\Tcl2EXE\win64\` | Console tools. The default, and the only choice for headless tools. |
| `freewrap.exe` | `C:\TCL\Tcl2EXE\win64\` | Tk GUI tools. An untrapped error opens a dialog that waits for a click, so never use it for something a server calls. |
| `win32\` versions | `C:\TCL\Tcl2EXE\win32\` | Only when the exe must run on 32-bit Windows. |
| Manual | `C:\TCL\Tcl2EXE\docs\freeWrapDocs.pdf` | freeWrap 6.75. The facts you need are in `references/freewrap-reference.md`. |

If freewrap is not at that path on this machine, ask the user where it is; the build script takes
it from the `FREEWRAP` environment variable.

## Workflow

1. **Survey the code.** Find the entry script (the one you would pass to `tclsh`). List every file
   the program sources, opens, loads or hands to another program at run time: scripts, templates,
   data. Note every `package require` and every `exec` / `open |`. These three lists decide the rest.
2. **Make the code wrap-safe** with the rules below. Most of them also make the source version more
   robust, so the source and the exe stay one code base.
3. **Write `build.bat`** from `assets/build.bat` (next to `src\`), set the exe name and file list.
4. **Build and verify** (section below). Do not call it done until the exe itself has been run.
5. If another program calls the tool, also read `references/headless-api.md` and start from
   `assets/headless_main.tcl`. If it uses a package, read `references/packages.md`.

## How the exe sees its files

freeWrap stores each wrapped file under `/zvfs` plus its full path at build time, minus the drive
letter: `C:\work\tool\src\core.tcl` becomes `/zvfs/work/tool/src/core.tcl`, whether you passed it as a
relative or absolute path. The first file is run as the main script, and `info script` returns its
`/zvfs` path. Every rule below follows from this.

## Wrap-safe rules

1. **Load your own files relative to the entry script.** At the top of the entry script:
   ```tcl
   set ::HERE [file dirname [info script]]
   source [file join $::HERE core.tcl]
   ```
   Because siblings keep their relative position inside `/zvfs`, this line finds them both from
   source and in the exe. Keep every wrapped file under the entry script's folder. Two look-alikes
   break: `source core.tcl` resolves against the current directory, so it works only when started
   from `src\`; `[file dirname [info nameofexecutable]]` is the real exe folder on disk, where the
   wrapped files are not (and from source it is the tclsh folder).

2. **Wrap every file the program reads.** A file left out of the wrap still works from source, so
   only running the exe reveals it. This is the most common failure.

3. **Wrapped files are read-only, and other programs cannot see them.** Only this Tcl interpreter can
   read `/zvfs`; `exec`, `cmd`, PowerShell, a CAD tool's `-tclfile`, Excel all get "file not found".
   Before handing a wrapped file to another program, copy it to a real folder:
   ```tcl
   set work [file join $::env(TEMP) mytool "[clock format [clock seconds] -format %Y%m%d_%H%M%S]_[pid]"]
   file mkdir $work
   file copy -force [file join $::HERE job.tcl] $work
   ```
   A per-run folder keeps concurrent runs apart. `file copy` works from source too;
   `::freewrap::unpack` exists only in the exe and by default drops files into the shared `%TEMP%`
   under their own name. Write outputs to a real folder (an output argument, the work folder),
   never next to the wrapped files.

4. **Do not find wrapped files with `glob`.** Inside the exe, `glob` lists only files of the last
   folder, misses subfolders, and returns paths with a bogus `C:` prefix. Name files and package
   folders explicitly. (`::zvfs::list */name.tcl` searches the wrap, but only in the exe.)

5. **Keep every `.tcl` file pure ASCII; write other characters as `\uXXXX`.** `source` decodes with
   the system code page (cp950 on Traditional Chinese Windows, cp1252 on English Windows), so a UTF-8
   Chinese string literal turns into mojibake, from source and in the exe alike. Set the encoding
   explicitly on files you read or write (`fconfigure $ch -encoding utf-8`), and keep anything
   printed for another program ASCII, because the console code page varies too. Check the bytes
   after writing a `.tcl` file: editors and AI file-writing tools sometimes save a `電` escape
   as the character itself, and the result looks right on screen. The template `build.bat` stops
   on any non-ASCII `.tcl` file for this reason.

6. **Write for Tcl 8.6.13, and test with the development tclsh as well.** The exe always runs its
   own Tcl 8.6.13 and its own package versions, whatever the machine has. The tclsh you develop
   with may be older with different package versions (Allegro/ASC 25.1's tclsh is 8.6.5 with tcllib
   json 1.1.2 and sqlite3 3.11.0; the exe has json 1.3.4 and sqlite3 3.40.0). No Tcl 8.7 or 9.0
   features, and run the tests under both.

7. **Know what an untrapped error does.** A freewrapTCLSH exe prints
   `Error sourcing /zvfs/...: <message>` to stderr and exits with code 1. `exit N` passes `N` through
   as the process exit code. For a personal tool that is fine; a tool another program calls must
   catch everything itself (`references/headless-api.md`).

8. **Command-line arguments arrive in the ANSI code page.** The exe decodes its arguments with the
   system code page, so a character outside it arrives as `?`: a Chinese file name on an English
   server, a Korean one even here. A plain tclsh gets them intact, so only the exe fails ("file not
   found"). If the tool takes file names that may hold such characters, recover the real arguments
   from the Unicode command line with twapi, which is inside freewrap:
   ```tcl
   # "?" cannot occur in a Windows path; if one shows up, the code page dropped a character.
   proc unicodeArgv {argv} {
       if {![string match {*\?*} $argv] || [catch {package require twapi}]} { return $argv }
       set wide [twapi::get_command_line_args [twapi::get_command_line]]
       if {[llength $wide] <= [llength $argv]} { return $argv }
       return [lrange $wide end-[expr {[llength $argv] - 1}] end]
   }
   set argv [unicodeArgv $argv]
   ```
   `assets/headless_main.tcl` already does this.

## Build

Copy `assets/build.bat` next to the tool's `src\` folder and fill in `APP` and the file list. It
runs freewrap from inside `src\` so the command line stays short, then checks both the exit code
and that the exe exists, because a failed wrap returns non-zero (4 = a listed file is missing,
6 = the main script is missing) and can leave a stray `dist\<APP>.zip` behind. It starts from an
empty `dist\` so an old exe can never pass for a new one.

- For many files (a vendored package), let `build.bat` write a list with `dir /s /b /a-d` and pass it
  with `-f`; full paths with spaces work. Keep the list out of `dist\`.
- The exe is about 9 MB: the Tcl runtime and bundled packages are inside.
- The build folder's path is stored inside the exe and appears in its error messages
  (`/zvfs/Users/<name>/...`). Harmless; build from a neutral folder if that matters.

## Verify: run the exe, not just the source

1. `build.bat` exits 0 and `dist\<APP>.exe` exists.
2. **Run the same tests against the source and against the exe.** Let the test script take the
   program as a command list, `[list $tclsh src/main.tcl]` or `[list dist/APP.exe]`, chosen by a flag
   such as `-dist`, so one test suite covers both. If the project has no tests, at least run the
   exe on one real input and one bad input and check output and exit code.
3. **Smoke-test from a clean folder:**
   ```
   powershell -NoProfile -ExecutionPolicy Bypass -Command "& '<this skill>\scripts\smoke_test.ps1' -Exe dist\APP.exe -ExpectExit 0 -Json -Arguments 'C:\full\input.csv','C:\full\out'"
   ```
   It copies the exe into an empty temp folder, runs it there with no stdin, and reports stdout,
   stderr and the exit code (`-Json` also checks the last stdout line is one JSON object). This
   catches files left out of the wrap and paths that depend on the current folder. Use `-Command`
   as shown, with each exe argument quoted (`'-timeout','5'` too): `-File` cannot pass the list.
   Pass full paths, since the working folder changes.
4. To run a script under the exe's exact runtime without wrapping, copy `freewrapTCLSH.exe` to any
   other name (say `fwtclsh.exe`): renamed, it runs scripts as tclsh 8.6.13 with the same bundled
   packages. One difference: when a script fails it prints `script error: <message>` and exits
   **0**, where tclsh and the exe exit 1. Use it for suites that report their own pass/fail count,
   never to judge success by its exit code.

Report the build command, the exe path and size, the test results for source and exe, and the smoke
test result. If something could not be verified (no real input, the called program is not on this
machine), say so plainly.

## Headless tools and extra packages

- **Called by a platform, scheduler or other program:** read `references/headless-api.md`. In short:
  a fixed argument contract, progress lines then exactly one ASCII JSON line on stdout, documented
  exit codes, one top-level `catch` so nothing escapes as a raw Tcl error, a per-run work folder,
  timeouts on any program it starts, no stdin and no GUI. `assets/headless_main.tcl` is a working
  entry script with all of that to start from.
- **`package require` of anything:** read `references/packages.md`. Many packages are already inside
  freewrap (tcllib, sqlite3, twapi, Thread, itcl, tdbc); others are copied into `src\vendor\`,
  wrapped with `-f`, and their exact folders added to `auto_path`. A parent folder on `auto_path`
  works from source but fails in the exe.
