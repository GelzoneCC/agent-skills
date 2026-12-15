# main.tcl -- MyTool.exe, a headless tool other programs call.
#
#   MyTool.exe <input file> <output folder> [-timeout <minutes>]
#
# Prints progress lines, then one JSON line (the result) as the last line of
# stdout, and exits with:
#   0  ran OK
#   1  bad arguments or input (nothing was done)
#   2  failed while running (the JSON message says why)
# JSON fields: status ("ok" or "error"), message, output (full path or "").
#
# Built with freewrapTCLSH (build.bat). Pure ASCII on purpose: source reads
# files in the system code page, so other characters go in as \u escapes.

set ::HERE [file dirname [info script]]
# source [file join $::HERE core.tcl]


# ---- output ---------------------------------------------------------------------
proc say {msg} {
    puts $msg
    flush stdout
}

# A JSON string in pure ASCII: everything outside printable ASCII is \u-escaped,
# so no console code page can garble it.
proc jstr {s} {
    set out "\""
    foreach ch [split $s ""] {
        scan $ch %c code
        if {$ch eq "\""} {
            append out "\\\""
        } elseif {$ch eq "\\"} {
            append out "\\\\"
        } elseif {$code < 32 || $code > 126} {
            append out [format "\\u%04x" $code]
        } else {
            append out $ch
        }
    }
    return "$out\""
}

proc jlist {items} {
    return "\[[join [lmap i $items {jstr $i}] ,]\]"
}

# Prints the result line and exits. fields: key -> value already in JSON form
# (jstr for strings, jlist for lists, plain numbers as they are).
proc finish {code fields} {
    set parts {}
    dict for {k v} $fields { lappend parts "[jstr $k]:$v" }
    puts "\{[join $parts ,]\}"
    flush stdout
    exit $code
}


# ---- arguments --------------------------------------------------------------------
# The exe decodes its arguments with the system code page, so a character outside
# it (a Chinese file name on an English server) arrives as "?". "?" cannot occur
# in a Windows path, so when one shows up, take the arguments from the Unicode
# command line instead (twapi is inside freewrap; a plain tclsh is not affected).
proc unicodeArgv {argv} {
    if {![string match {*\?*} $argv] || [catch {package require twapi}]} { return $argv }
    set wide [twapi::get_command_line_args [twapi::get_command_line]]
    if {[llength $wide] <= [llength $argv]} { return $argv }
    return [lrange $wide end-[expr {[llength $argv] - 1}] end]
}

proc parseArgs {argv} {
    set usage "usage: MyTool.exe <input file> <output folder> \[-timeout <minutes>\]"
    set pos {}
    set opt [dict create timeout 10]
    for {set i 0} {$i < [llength $argv]} {incr i} {
        set a [lindex $argv $i]
        if {$a in {-timeout}} {
            if {$i + 1 >= [llength $argv]} { error "$a needs a value. $usage" }
            dict set opt [string range $a 1 end] [lindex $argv [incr i]]
        } elseif {[string match -* $a]} {
            error "unknown option $a. $usage"
        } else {
            lappend pos $a
        }
    }
    if {[llength $pos] != 2} { error $usage }
    lassign $pos input outDir
    set input [file normalize $input]
    if {![file isfile $input]} { error "input file not found: $input" }
    set t [dict get $opt timeout]
    if {![string is double -strict $t] || $t <= 0} {
        error "-timeout must be a positive number of minutes, got '$t'"
    }
    return [dict create input $input outDir [file normalize $outDir] timeout $t]
}


# ---- main ---------------------------------------------------------------------------
proc main {argv} {
    if {[catch {parseArgs [unicodeArgv $argv]} a]} {
        finish 1 [dict create status [jstr error] message [jstr $a] output [jstr ""]]
    }
    set outDir [dict get $a outDir]
    if {[catch {file mkdir $outDir} e]} {
        finish 1 [dict create status [jstr error] message [jstr "cannot create the output folder: $e"] output [jstr ""]]
    }
    say "MyTool: [file nativename [dict get $a input]]"

    # ---- the work: replace this with the tool's own logic ----
    # Output names carry time and pid: two calls in the same second must not collide.
    set in [open [dict get $a input] r]
    fconfigure $in -encoding utf-8
    set lines [llength [split [string trimright [read $in] \n] \n]]
    close $in
    set out [file join $outDir "MyTool_[clock format [clock seconds] -format %Y%m%d_%H%M%S]_[pid].txt"]
    set f [open $out w]
    fconfigure $f -encoding utf-8
    puts $f "lines: $lines"
    close $f
    # ----------------------------------------------------------

    finish 0 [dict create status [jstr ok] message [jstr ""] output [jstr [file nativename $out]] lines $lines]
}

# Anything unexpected still ends as a JSON line with exit code 2, never as a raw
# Tcl error on stderr (which would exit with 1, the code for bad input).
if {[catch {main $argv} err opts]} {
    finish 2 [dict create status [jstr error] message [jstr "internal error: $err"] \
        output [jstr ""] detail [jstr [dict get $opts -errorinfo]]]
}
