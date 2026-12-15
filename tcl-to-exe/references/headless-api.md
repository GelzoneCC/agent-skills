# Headless Tcl exe: a tool other programs call

Read this when the exe is started by a web platform, a scheduler, a CI job or another program
rather than by a person at a console. The caller cannot see a dialog, answer a prompt or read a Tcl
stack trace; it sees an exit code and whatever is on stdout. Everything below serves that reader.
`assets/headless_main.tcl` implements the parts marked (template) and runs as is.

## Contents

1. The contract
2. Output: progress, then one JSON line
3. Exit codes
4. Catch everything at the top
5. No interaction
6. Files and concurrency
7. Running another program
8. Test hooks and tests

## 1. The contract

Write the contract in the entry script's header comment and in the README before writing code: the
command line, every JSON field, every exit code. The platform developer codes against it, so change
it only on purpose.

```
MyTool.exe <input file> <output folder> [-timeout <minutes>]
```

- Required values are positional; optional ones are `-name value`. (template)
- Normalize every path with `file normalize` and check inputs before starting long work. Bad
  input is a quick exit 1 with the usage text in the message, not a failure ten minutes later. (template)
- Unknown options are errors, not ignored: a typo should not silently change behaviour. (template)
- File names can hold characters outside the server's ANSI code page (Chinese on an English server);
  the exe would receive them as `?`. `unicodeArgv` takes them from the Unicode command line
  instead (SKILL.md rule 8). (template)

## 2. Output: progress, then one JSON line

- Progress lines go to stdout, flushed after each (`puts` + `flush stdout`); pipes buffer, and a
  caller watching a log wants lines as they happen. (template `say`)
- The **last** stdout line is exactly one JSON object, and nothing is printed after it. The caller
  takes the last non-empty line and parses it. (template `finish`)
- Keep the JSON pure ASCII: escape everything outside printable ASCII as `\uXXXX`. The console code
  page of the caller is unknown (cp950 here, cp1252 or UTF-8 elsewhere); ASCII survives all of them,
  and every JSON parser decodes the escapes. (template `jstr`)
- Always include `status` (`ok` / `error`) and `message` (empty when there is nothing to say). Add
  what the caller needs to act: output file paths (full, native), counts, lists of failed items, a
  work folder kept for diagnosis. Example from SubSync.exe:
  ```json
  {"status":"ok","mode":"check","design":"sas_expander","counts":{"OK":144,"MISSING":5},"report":"D:\\out\\SUB_Sync_..._Check.xlsx","failed":[],"message":"","workDir":""}
  ```
- tcllib's `json::write` is inside freewrap and also in ASC's tclsh, but the template's 20-line
  writer needs no package and controls the ASCII escaping, so prefer it for the result line.

## 3. Exit codes

Small, documented, stable. The caller branches on the code and reads details from the JSON.

| Code | Meaning | Example |
|---|---|---|
| 0 | Ran OK | Report written |
| 1 | Bad arguments or input; nothing was done | Missing file, wrong mode |
| 2 | Failed while running | Called program crashed, timed out, wrote no result |
| 3 | Finished, but part of the work failed | Apply ran; 2 of 40 writes failed (listed in JSON) |

Keep "partial" separate from "failed" when the caller should treat them differently. Do not reuse
1 for internal errors: an untrapped Tcl error also exits with 1, so the caller could not tell a
bug from bad input (section 4).

## 4. Catch everything at the top

An untrapped error in a freewrapTCLSH exe prints `Error sourcing /zvfs/...: <message>` to stderr
and exits 1, with no JSON line. Wrap the whole program in one `catch` that turns any surprise into
the normal result format with code 2 and the stack trace in a `detail` field (template, last lines).
Expected failures (bad input, a called program failing) should still be reported deliberately,
with their own message, before they reach that catch.

## 5. No interaction

- Never read stdin (`gets stdin`) and never wait for a key. The caller may not even connect stdin;
  the smoke test closes it to prove the tool does not wait.
- No Tk, no dialogs: build with `freewrapTCLSH.exe`. A `freewrap.exe` (Tk) build shows untrapped
  errors in a message box that waits for a click, which on a server means a process that hangs
  until someone kills it.
- No dependence on the current directory, the user's profile, mapped drives or an interactive
  login; the platform's service account may have none of them.

## 6. Files and concurrency

Assume the platform runs several calls at once and that a call can be killed at any time.

- **Inputs:** read only, unless writing to them is the tool's job; then say so in the contract and
  let the caller pass a working copy (SubSync's apply mode saves into the project it is given).
- **Outputs:** into the output folder argument, with unique names (`<Tool>_<input>_<yyyyMMdd_HHmmss>`),
  never next to the exe or the inputs unless the contract says so.
- **Scratch:** a per-run work folder, `%TEMP%\<tool>\<yyyyMMdd_HHmmss>_<pid>`. Delete it on success;
  on failure keep it and report its path in the JSON so someone can look. Never a fixed temp file
  name: two calls would overwrite each other.
- Wrapped files that another program must read are copied into the work folder first (SKILL.md,
  rule 3).

## 7. Running another program

When the exe drives another program (a CAD tool in batch mode, a converter), it must not hang
forever and must not deadlock on a full pipe. The pattern from SubSync.exe:

```tcl
# Runs $cmd (a list), collecting its output, until it ends or $timeoutMs passes.
# Returns {exitedNormally output}.
proc runWithTimeout {cmd timeoutMs} {
    set deadline [expr {[clock milliseconds] + $timeoutMs}]
    set ::run_out ""
    set ::run_ended 0
    set ch [open |[concat $cmd [list 2>@1]] r]
    fconfigure $ch -blocking 0
    fileevent $ch readable [list runDrain $ch]
    while {!$::run_ended} {
        after 1000 {set ::run_wake 1}
        vwait ::run_wake
        if {[clock milliseconds] > $deadline} {
            foreach p [pid $ch] { catch {exec taskkill /PID $p /T /F} }
            catch {close $ch}
            return [list 0 $::run_out]
        }
    }
    return [list 1 $::run_out]
}
proc runDrain {ch} {
    if {[catch {read $ch} data]} { set data "" }
    append ::run_out $data
    if {[eof $ch]} {
        fconfigure $ch -blocking 1
        catch {close $ch}
        set ::run_ended 1
    }
}
```

- Read the output continuously (the `fileevent`); a child that fills the pipe buffer blocks forever.
- `taskkill /T /F` kills the whole process tree; GUI-capable tools often start children.
- Some launchers return before the real work ends (`syscap.exe` did). Have the job write a status
  file as its last act (`ok` or `error` plus a reason) and treat "ended without a status file" as
  failure; wait for the file, within the same deadline.
- A program that finishes its job but does not exit (ASC replaced `exit`) gets a grace period after
  the status file appears, then is killed; its result is still used, and the JSON message says so.
- Copy the job script and any wrapped file it needs into the work folder first; the child cannot
  read `/zvfs`.

## 8. Test hooks and tests

- Let an environment variable replace the external program with a command list, so tests can use a
  fake (SubSync: `SUB_SYNC_SYSCAP` = `tclsh tests/fake_syscap.tcl`), and another shorten long grace
  periods. Name them after the tool and document them as test-only.
- Make the test script take the program under test as a command list and run the same suite on
  `[list $tclsh src/main.tcl]` and on `[list dist/MyTool.exe]`. The exe run is the one that catches
  files missing from the wrap and Tcl version differences.
- Cover: good input, each bad-input path (exit 1 and a usable message), the called program failing,
  timing out, and finishing without a result; check the JSON fields and exit code each time.
