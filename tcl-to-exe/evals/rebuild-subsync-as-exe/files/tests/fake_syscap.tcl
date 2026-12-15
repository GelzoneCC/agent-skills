# fake_syscap.tcl -- stands in for `syscap.exe -tclfile <job.tcl>` in the tests.
#
#     tclsh fake_syscap.tcl -tclfile <job.tcl>
#
# Stubs every System Capture command asc_job.tcl uses, over a fake design
# loaded from $env(SUB_SYNC_FAKE_STATE), then sources the job. Property edits
# only persist through saveAll, as in ASC: on exit the saved state is written
# back to the state file, so an apply followed by a check sees the result.
# Calls are logged to $env(SUB_SYNC_FAKE_LOG).
#
# Like ASC (share/cdssetup/canvas/resources/unison/init.tcl), Tcl's exit is
# renamed _exit and `exit` is replaced by an override that only ends the
# process in automation mode; a job that returns leaves "ASC" running.
#
# State dict: cpm design cells extraCellPages behavior unselectable
#             pages {view name ids}... insts {id {spath ref props}}...
# behavior: normal | openfail | noresult | hang | noexit (even _exit hangs)

set ::stateFile $env(SUB_SYNC_FAKE_STATE)
set ::logFile   $env(SUB_SYNC_FAKE_LOG)
set f [open $::stateFile r]
fconfigure $f -encoding utf-8
set ::S [read $f]
close $f

proc t_log {args} {
    set f [open $::logFile a]
    fconfigure $f -encoding utf-8
    puts $f [join $args " "]
    close $f
}

switch -- [dict get $::S behavior] {
    hang     { t_log hang; vwait forever }
    noresult { t_log noresult; exit 0 }
}

array set ::P {}          ;# id -> current props
array set ::SAVED {}      ;# id -> props as last saved
array set ::INST {}       ;# id -> {spath ref}
array set ::BYSPATH {}    ;# spath -> id
set ::PAGES [dict create] ;# view -> ids
dict for {id d} [dict get $::S insts] {
    lassign $d sp ref props
    set ::P($id) $props
    set ::SAVED($id) $props
    set ::INST($id) [list $sp $ref]
    set ::BYSPATH($sp) $id
}
foreach pg [dict get $::S pages] {
    lassign $pg view name ids
    dict set ::PAGES $view $ids
}
set ::ACTIVE ""
set ::SEL {}
set ::BATCH 0

namespace eval ::sch { variable DBTInst 1 DBTrue 1 DBFalse 0 }
namespace eval ::cps { variable eCPS_AUTOMATION_ENABLED 7 }
namespace eval ::schPageUtils {}
package provide schPageUtils 1.0

set ::AUTO 0
proc ::cps::setSuppressDialog {v} { t_log setSuppressDialog $v }
proc ::cps::getAutomationMode {} { return $::AUTO }
proc ::cps::setAutomationMode {m} { set ::AUTO [expr {$m == $::cps::eCPS_AUTOMATION_ENABLED}] }
proc ::cps::exitApp {code} { t_log exitApp }
proc ::cps::getDirectiveValue {section key} { return worklib }
proc ::openProject {path open} {
    t_log openProject $path
    if {[dict get $::S behavior] eq "openfail"} { error "cannot open project $path" }
    if {[file normalize $path] ne [file normalize [dict get $::S cpm]]} { error "unexpected project $path" }
}
proc ::sch::closeProject {} { t_log closeProject; return 1 }
proc ::sch::enterBatchMode {} { incr ::BATCH }
proc ::sch::leaveBatchMode {} { incr ::BATCH -1 }
proc ::sch::dbGetCellNames {lib} { return [dict get $::S cells] }
proc ::sch::dbGetPageNames {lib cell} {
    if {$cell eq [dict get $::S design]} { return [dict keys $::PAGES] }
    return [dict get $::S extraCellPages]
}
proc ::schPageUtils::getDesignPagesAllInfo {} { return [dict keys $::PAGES] }
proc ::schPageUtils::getPagesInfoSize {info} { return [llength $info] }
proc ::schPageUtils::getPageId {info i} { return [lindex $info [expr {$i - 1}]] }
proc ::openItem {view type kind} {
    if {![dict exists $::PAGES $view]} { error "no page $view" }
    set ::ACTIVE $view
}
proc ::closeItem {view args} { set ::ACTIVE "" }
proc ::sch::dbGetActivePage {} { return "pg:$::ACTIVE" }
proc ::sch::dbGetPageItems {pg} { return [dict get $::PAGES [string range $pg 3 end]] }
proc ::sch::dbGetType {id} { return [expr {[info exists ::INST($id)] ? 1 : 2}] }
proc ::sch::dbGetSPath {id} { return [lindex $::INST($id) 0] }
proc ::sch::dbxGetRefDesAndOriginFromInstSpath {sp} {
    set ref [lindex $::INST($::BYSPATH($sp)) 1]
    if {$ref eq ""} { error "no refdes" }
    return [list [list refdes $ref] [list origin 1]]
}
proc ::sch::dbGetPropertyValueFromSPath {sp name} {
    set props $::P($::BYSPATH($sp))
    if {![dict exists $props $name]} { error "property $name not found" }
    return [dict get $props $name]
}
proc ::sch::dbSelectObjectById {id open} {
    if {[lindex $::INST($id) 1] in [dict get $::S unselectable]} { return 0 }
    set ::SEL [list $id]
    return 1
}
proc ::sch::dbGetSelectedItems {pg} { return $::SEL }
proc ::selectObject {what} {
    if {$what ne "none"} { error "unexpected selectObject $what" }
    set ::SEL {}
}
proc ::addProp {args} {
    array set a $args
    if {![llength $::SEL]} { error "nothing selected" }
    foreach id $::SEL {
        # Real behaviour on an existing property is unknown; refuse it.
        if {[dict exists $::P($id) $a(-name)]} { error "$a(-name) already exists" }
        dict set ::P($id) $a(-name) $a(-value)
        t_log addProp [lindex $::INST($id) 1] $a(-name) $a(-value) $a(-type) $a(-display)
    }
}
proc ::deleteProp {args} {
    array set a $args
    foreach id $::SEL {
        dict unset ::P($id) $a(-name)
        t_log deleteProp [lindex $::INST($id) 1] $a(-name)
    }
}
proc ::saveAll {} {
    array set ::SAVED [array get ::P]
    t_log saveAll
    return 0
}

rename ::exit ::t_exit
# ASC's cpAppT::exitOverride
proc ::exit {args} {
    ::cps::exitApp 0
    if {$::AUTO} { ::_exit }
}
# Tcl's own exit, as ASC renames it
proc ::_exit {args} {
    set insts [dict create]
    dict for {id d} [dict get $::S insts] {
        lassign $d sp ref props
        dict set insts $id [list $sp $ref $::SAVED($id)]
    }
    dict set ::S insts $insts
    set f [open $::stateFile w]
    fconfigure $f -encoding utf-8
    puts -nonewline $f $::S
    close $f
    if {$::BATCH != 0} { t_log batch-unbalanced $::BATCH }
    t_log exit
    if {[dict get $::S behavior] eq "noexit"} { t_log noexit; vwait forever }
    ::t_exit 0
}

set i [lsearch -exact $argv -tclfile]
if {$i < 0} { puts stderr "usage: fake_syscap.tcl -tclfile <job.tcl>"; ::t_exit 9 }
source [lindex $argv [expr {$i + 1}]]
t_log job-returned-without-exit
vwait forever   ;# like ASC: the application stays open
