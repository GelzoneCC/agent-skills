# main.tcl -- SubSync.exe, the entry point the web platform calls.
#
#   SubSync.exe <project .cpm> <check|apply> <output folder> [-timeout <minutes>] [-spb <SPB folder>]
#
# Checks (and with "apply" fixes) the schematic SUB property of an Allegro X
# System Capture project against its variant functions, with no person in ASC:
#   1. checks the input: the .cpm, and logic/<name>.sdax holding variant.dat
#   2. writes a job script to a fresh work folder under %TEMP%\sub_sync
#   3. runs <newest C:\Cadence\SPB_*>\tools\bin\syscap.exe -tclfile job.tcl,
#      which runs asc_job.tcl inside System Capture and exits
#   4. turns the job's result.tsv into <output folder>\SUB_Sync_<design>_<Check|Apply>_<time>.xlsx
#   5. prints progress, then one JSON line (the API result), and exits:
#        0 ran OK   1 bad arguments or input   2 ASC failed, timed out or wrote no result
#        3 apply finished, but some writes FAILED
#
# Apply saves into the project it is given; the caller passes a working copy.
# Nothing is copied into the Cadence installation. On error the work folder is
# kept and named in the JSON; on success it is deleted. If System Capture
# finishes the job but does not exit within 120 s, it is stopped and the
# result is still used (the JSON message says so).
# For tests only: env SUB_SYNC_SYSCAP (a command list) replaces syscap.exe,
# env SUB_SYNC_GRACE_SEC replaces the 120 s.
#
# Built with freewrapTCLSH (build.bat). Pure ASCII on purpose.

set ::SS_HERE [file dirname [info script]]
source [file join $::SS_HERE core.tcl]
source [file join $::SS_HERE xlsx.tcl]

proc ss_say {msg} {
    puts $msg
    flush stdout
}


# ---- JSON result ----------------------------------------------------------------
# Pure ASCII: everything else is \u-escaped, so the console code page cannot
# garble it.
proc ss_jstr {s} {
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

# Prints the JSON line and exits. res: status mode design counts report failed
# message workDir (counts is a status -> number dict, failed a list).
proc ss_finish {code res} {
    set counts {}
    dict for {k v} [dict get $res counts] { lappend counts "[ss_jstr $k]:$v" }
    set parts {}
    foreach k {status mode design} { lappend parts "[ss_jstr $k]:[ss_jstr [dict get $res $k]]" }
    lappend parts "\"counts\":\{[join $counts ,]\}"
    lappend parts "\"report\":[ss_jstr [dict get $res report]]"
    lappend parts "\"failed\":\[[join [lmap f [dict get $res failed] {ss_jstr $f}] ,]\]"
    foreach k {message workDir} { lappend parts "[ss_jstr $k]:[ss_jstr [dict get $res $k]]" }
    puts "\{[join $parts ,]\}"
    flush stdout
    exit $code
}


# ---- arguments and environment ---------------------------------------------------
proc ss_args {argv} {
    set usage "usage: SubSync.exe <project .cpm> <check|apply> <output folder>\
               \[-timeout <minutes>\] \[-spb <SPB folder>\]"
    set pos {}
    set opt [dict create timeout 30 spb ""]
    for {set i 0} {$i < [llength $argv]} {incr i} {
        set a [lindex $argv $i]
        if {$a in {-timeout -spb}} {
            if {$i + 1 >= [llength $argv]} { error "$a needs a value. $usage" }
            dict set opt [string range $a 1 end] [lindex $argv [incr i]]
        } elseif {[string match -* $a]} {
            error "unknown option $a. $usage"
        } else {
            lappend pos $a
        }
    }
    if {[llength $pos] != 3} { error $usage }
    lassign $pos cpm mode out
    set mode [string tolower $mode]
    if {$mode ni {check apply}} { error "mode must be check or apply, got '$mode'. $usage" }
    set cpm [file normalize $cpm]
    if {[string tolower [file extension $cpm]] ne ".cpm" || ![file isfile $cpm]} {
        error "not a .cpm file: $cpm"
    }
    set t [dict get $opt timeout]
    if {![string is double -strict $t] || $t <= 0} { error "-timeout must be a positive number of minutes, got '$t'" }
    return [list $cpm $mode [file normalize $out] $t [dict get $opt spb]]
}

proc ss_versionCompare {a b} {
    foreach x [split $a .] y [split $b .] {
        if {$x eq ""} { set x 0 }
        if {$y eq ""} { set y 0 }
        if {$x != $y} { return [expr {$x > $y ? 1 : -1}] }
    }
    return 0
}

# The command that starts System Capture: syscap.exe of the given SPB folder,
# else of the newest C:/Cadence/SPB_<version>.
proc ss_syscap {spb} {
    if {[info exists ::env(SUB_SYNC_SYSCAP)] && $::env(SUB_SYNC_SYSCAP) ne ""} {
        return $::env(SUB_SYNC_SYSCAP)
    }
    if {$spb eq ""} {
        set bestVer ""
        foreach d [glob -nocomplain -type d C:/Cadence/SPB_*] {
            if {![regexp {^SPB_([0-9]+(?:\.[0-9]+)*)$} [file tail $d] -> ver]} { continue }
            if {![file exists [file join $d tools bin syscap.exe]]} { continue }
            if {$bestVer eq "" || [ss_versionCompare $ver $bestVer] > 0} {
                set spb $d
                set bestVer $ver
            }
        }
        if {$spb eq ""} { error "no C:/Cadence/SPB_*/tools/bin/syscap.exe found; pass -spb <SPB folder>" }
    }
    set exe [file join $spb tools bin syscap.exe]
    if {![file exists $exe]} { error "syscap.exe not found: $exe" }
    return [list $exe]
}


# ---- running System Capture ------------------------------------------------------
proc ss_drain {ch} {
    if {[catch {read $ch} data]} { set data "" }
    append ::ss_out $data
    if {[eof $ch]} {
        fconfigure $ch -blocking 1
        catch {close $ch}
        set ::ss_ended 1
    }
}

proc ss_kill {ch} {
    foreach p [pid $ch] { catch {exec taskkill /PID $p /T /F} }
    catch {close $ch}
}

# Runs "$cmd -tclfile $job" and waits until it ends and $statusFile exists, or
# until the timeout. Once the job has written $statusFile (project closed,
# everything saved), System Capture gets $graceMs to exit and is then stopped.
# Returns {error note}: error is "" on success; note says if ASC was stopped.
proc ss_runAsc {cmd job statusFile timeoutMs graceMs} {
    set deadline [expr {[clock milliseconds] + $timeoutMs}]
    set ::ss_out ""
    set ::ss_ended 0
    set cwd [pwd]
    catch {cd [file dirname [lindex $cmd 0]]}   ;# like the B5 tools: run from tools/bin
    set rc [catch {open |[concat $cmd [list -tclfile $job 2>@1]] r} ch]
    cd $cwd
    if {$rc} { return [list "cannot start System Capture: $ch" ""] }
    fconfigure $ch -blocking 0
    fileevent $ch readable [list ss_drain $ch]
    set statusAt 0
    while {!$::ss_ended} {
        after 1000 {set ::ss_wake 1}
        vwait ::ss_wake
        set now [clock milliseconds]
        if {$now > $deadline} {
            ss_kill $ch
            return [list "System Capture did not finish within the timeout; it was stopped" ""]
        }
        if {[file exists $statusFile]} {
            if {!$statusAt} {
                set statusAt $now
            } elseif {$now - $statusAt > $graceMs} {
                ss_kill $ch
                return [list "" "System Capture finished the job but did not exit; it was stopped"]
            }
        }
    }
    # The launcher may return before the job ends: wait for the status file.
    while {![file exists $statusFile] && [clock milliseconds] < $deadline} {
        after 1000
    }
    if {![file exists $statusFile]} {
        return [list "System Capture ended without a result (see job.log in the work folder)" ""]
    }
    return [list "" ""]
}


# ---- main ---------------------------------------------------------------------------
proc ss_main {argv} {
    set res [dict create status error mode "" design "" counts {} report "" failed {} \
        message "" workDir ""]
    set note ""
    if {[catch {ss_args $argv} a]} {
        dict set res message $a
        ss_finish 1 $res
    }
    lassign $a cpm mode outDir timeout spb
    dict set res mode $mode
    set sdax [ss_sdaxOfCpm $cpm]
    if {![file exists $sdax]} {
        dict set res message "design archive not found: $sdax"
        ss_finish 1 $res
    }
    if {[catch {ss_readSdaxFile $sdax variant.dat} r]} {
        dict set res message "cannot read the variant from $sdax: $r"
        ss_finish 1 $res
    }
    dict set res design [lindex $r 0]
    if {[catch {file mkdir $outDir} e]} {
        dict set res message "cannot create the output folder: $e"
        ss_finish 1 $res
    }
    if {[catch {ss_syscap $spb} cmd]} {
        dict set res message $cmd
        ss_finish 2 $res
    }

    set tmp [expr {[info exists ::env(TEMP)] ? $::env(TEMP) : [file dirname $outDir]}]
    set work [file normalize [file join $tmp sub_sync \
        "[clock format [clock seconds] -format %Y%m%d_%H%M%S]_[pid]"]]
    file mkdir $work
    file copy -force [file join $::SS_HERE core.tcl] [file join $::SS_HERE asc_job.tcl] $work
    set job [file join $work job.tcl]
    set f [open $job w]
    puts $f [list source [file join $work core.tcl]]
    puts $f [list source [file join $work asc_job.tcl]]
    puts $f [list ss_job $cpm $sdax $mode $work]
    close $f

    ss_say "SubSync: $mode [file nativename $cpm]"
    ss_say "  System Capture: [file nativename [lindex $cmd end]]"
    ss_say "  work folder: [file nativename $work]"
    set status [file join $work status.txt]
    # Grace for ASC to exit after the job: closeProject alone took ~40 s on a
    # 44-page design. Env SUB_SYNC_GRACE_SEC is for tests only.
    set grace 120
    if {[info exists ::env(SUB_SYNC_GRACE_SEC)]} { set grace $::env(SUB_SYNC_GRACE_SEC) }
    lassign [ss_runAsc $cmd $job $status [expr {int($timeout * 60000)}] [expr {int($grace * 1000)}]] err note
    if {[file exists [file join $work job.log]]} {
        set f [open [file join $work job.log] r]
        foreach line [split [string trimright [read $f]] \n] { ss_say "  | $line" }
        close $f
    }
    if {$err eq ""} {
        set f [open $status r]
        fconfigure $f -encoding utf-8
        set lines [split [string trimright [read $f]] \n]
        close $f
        if {[lindex $lines 0] ne "ok"} {
            set err "System Capture job failed: [join [lrange $lines 1 end] { }]"
        } elseif {![file exists [file join $work result.tsv]]} {
            set err "System Capture job wrote no result.tsv"
        }
    }
    if {$err ne ""} {
        dict set res message $err
        dict set res workDir [file nativename $work]
        ss_finish 2 $res
    }

    lassign [ss_readTsv [file join $work result.tsv]] meta rows
    set counts [dict create]
    foreach {s st meaning} $::SS_XL_STATUS { dict set counts $s 0 }
    set failed {}
    foreach r $rows {
        dict incr counts [dict get $r status]
        if {[string match FAILED* [dict get $r result]]} { lappend failed [dict get $r ref] }
    }
    set label [expr {$mode eq "apply" ? "Apply" : "Check"}]
    set xlsx [file join $outDir \
        "SUB_Sync_[dict get $res design]_${label}_[clock format [clock seconds] -format %Y%m%d_%H%M%S].xlsx"]
    if {[catch {ss_writeXlsx $xlsx $meta $rows} e]} {
        dict set res message "cannot write the report: $e"
        dict set res workDir [file nativename $work]
        ss_finish 2 $res
    }
    file delete -force $work
    dict set res status ok
    dict set res counts $counts
    dict set res report [file nativename $xlsx]
    dict set res failed [lsort -dictionary $failed]
    set msgs {}
    if {[llength $failed]} { lappend msgs "[llength $failed] write(s) failed" }
    if {$note ne ""} { lappend msgs $note }
    dict set res message [join $msgs "; "]
    ss_finish [expr {[llength $failed] ? 3 : 0}] $res
}

ss_main $argv
