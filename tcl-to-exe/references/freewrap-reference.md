# freeWrap 6.75 reference

The facts from `C:\TCL\Tcl2EXE\docs\freeWrapDocs.pdf` that matter for wrapping Tcl tools, plus
behaviour checked on this machine (marked "checked").

## Command line

```
freewrapTCLSH main.tcl [-debug] [-f FileLoadList] [-forcewrap] [-i ICOfile] [-o OutFile] [-p] [-w freewrapProg] [-0..-9] File1 ... FileN
```

| Option | Effect |
|---|---|
| first file | The main script; run when the exe starts. |
| `File1 ... FileN` | More files to wrap (text or binary), relative or full paths. |
| `-o OutFile` | Name or path of the exe. Without it the exe goes in the current directory. |
| `-f list.txt` | Wrap every file named in `list.txt`, one per line. Can repeat; mixes with plain file names. Full paths with spaces work (checked). |
| `-i app.ico` | Replace the exe icon (Windows). Only BMP-format icons of the same sizes as freeWrap's own (16, 32, 48, 128, 256 px) are replaced; PNG icons are not. |
| `-p` | Make a `.fwp` program package (no exe part, not encrypted), run with a renamed freewrap. |
| `-w prog` | Attach the wrap to another freewrap binary (e.g. build a win32 exe with the win64 freewrap, or a Linux one). |
| `-0` ... `-9` | Compression level (`-9` smallest). |
| `-forcewrap` | Wrap even if this freewrap copy has been renamed. |
| `-debug` | Show freewrap's console while wrapping. |

Exit codes (checked): 0 on success; 4 when a listed file is missing; 6 when the main script is
missing; the message starts with `freeWrap error!:`. A failed wrap can leave `<OutFile>.zip`.

## Files inside the exe

- Stored as `/zvfs/<full build path without the drive letter>`, case as at build time; relative
  command-line names are stored by their full path too (checked). The exe can move freely; the
  internal paths do not change.
- Wrapped files are encrypted in the exe, read-only, and visible only to the exe's own interpreter
  (`source`, `open`/`read`, `file exists`, `load`, `image create`). They cannot be deleted or written,
  and another process cannot open them (checked: `cmd /c type` fails on a wrapped path).
- `glob` inside `/zvfs` lists only files of the final folder, no subfolders, and prefixes results
  with `C:` (checked); do not use it to find wrapped files.
- `info script` in the main script is its `/zvfs` path; `info nameofexecutable` is the real exe on
  disk (checked).

## Command-line arguments

The exe decodes `argv` with the system ANSI code page; characters outside it arrive as `?`
(checked: a Korean file name on this cp950 machine; a plain tclsh got it intact). twapi, which is
inside freewrap, recovers them: `twapi::get_command_line_args [twapi::get_command_line]` returns the
Unicode arguments, program name first (checked). SKILL.md rule 8 has the guarded version.

## The `::freewrap` namespace (exists only when running under freewrap)

| Name | What it is |
|---|---|
| `::freewrap::runMode` | `wrappedExec` (a wrapped exe), `standAloneShell` (renamed freewrap running a script), `interactiveShell`, `programPackage`. |
| `::freewrap::unpack file ?destdir?` | Copy a wrapped file to disk; returns the new full path or "". Without `destdir`, the system temp folder under the file's own name (shared between runs). |
| `::freewrap::iswrapped file` | 1 if `file` is a freewrapped exe. |
| `::freewrap::patchLevel` | freeWrap revision used to wrap. |
| `::freewrap::getSpecialDir DESKTOP` | Windows special folders (APPDATA, DESKTOP, PERSONAL, STARTUP, ...). |
| `::freewrap::makeZIP` | Create or update ZIP archives (Info-Zip-like options). |
| `::zvfs::list pattern` | Glob-style search of the wrap's file names, e.g. `::zvfs::list */pkgIndex.tcl`. |

Code that must also run from source should not depend on these; when it must, guard with
`[namespace exists ::freewrap]`.

## Untrapped errors

| Program | Behaviour |
|---|---|
| freewrapTCLSH exe | Message on stderr (`Error sourcing <script>: <msg>`), exit code 1 (checked). |
| Renamed freewrapTCLSH running a script | Prints `script error: <msg>`, exit code **0** (checked). `exit N` still gives N. |
| freewrap (Tk) exe | A message window that must be clicked before the program continues. |

## Renamed freewrap as a shell

A copy of `freewrapTCLSH.exe` under any other name is a stand-alone tclsh 8.6.13 with the bundled
packages (checked): `fwtclsh.exe script.tcl args`. A renamed `freewrap.exe` is a stand-alone wish.
Use it to run tests under the exe's runtime without wrapping, but not to judge success by exit
code: a failing script exits 0 there (table above).
