# asc_job.tcl -- the part of SUB Sync that runs inside Allegro X System Capture
# 25.1, started by SubSync.exe as `syscap -tclfile job.tcl`. Needs core.tcl.
#
#     ss_job <cpm> <sdax> <check|apply> <workDir>
#
# Opens the project, reads every instance's SUB, compares it with the variant
# (variant.dat inside the .sdax), and in apply mode writes SUB and saves. It
# writes <workDir>/result.tsv and <workDir>/status.txt ("ok", or "error" and a
# message), logs to <workDir>/job.log, and always ends System Capture (ss_quit)
# so the caller is never left waiting on an open ASC.
#
# The page walk follows the B5_ASCSchConverter batch tools (UpdateObject.tcl),
# which run the same way: schPageUtils pages, openItem/closeItem, select by id,
# addProp, saveAll.
#
# Pure ASCII on purpose: `source` decodes with the system encoding.

proc ss_log {msg} {
    set f [open [file join $::SS_WORK job.log] a]
    puts $f "[clock format [clock seconds] -format %H:%M:%S] $msg"
    close $f
}

proc ss_prop {sp name} {
    set v ""
    catch {set v [sch::dbGetPropertyValueFromSPath $sp $name]}
    return [string trim $v]
}

proc ss_refdes {sp} {
    set rd ""
    if {![catch {sch::dbxGetRefDesAndOriginFromInstSpath $sp} r]} {
        catch {
            array set a [join $r]
            if {[info exists a(refdes)]} { set rd $a(refdes) }
        }
    }
    if {$rd eq ""} { set rd [ss_prop $sp LOCATION] }
    return [string toupper [string trim $rd]]
}

proc ss_instType {} {
    if {[info exists ::sch::DBTInst]} { return $::sch::DBTInst }
    return [sch::dbName2Type Inst]
}

# Blocks would need SUB on each occurrence, which is not handled yet. Stop
# rather than write to a shared block master.
proc ss_checkFlat {} {
    set lib [cps::getDirectiveValue GLOBAL def_worklib]
    if {$lib eq ""} { return }
    set cells {}
    foreach cell [sch::dbGetCellNames $lib] {
        if {![catch {sch::dbGetPageNames $lib $cell} pages] && [llength $pages]} {
            lappend cells $cell
        }
    }
    if {[llength $cells] > 1} {
        error "hierarchical design (schematic cells: [join $cells {, }]). Only flat designs are supported."
    }
}

# Returns the design's pages as a list of {view name}.
proc ss_pages {} {
    package require schPageUtils
    set info [schPageUtils::getDesignPagesAllInfo]
    if {[llength [info commands schPageUtils::getPagesInfoSize]]} {
        set n [schPageUtils::getPagesInfoSize $info]
    } else {
        set n [schPageUtils::getPageInfoSize $info]
    }
    set out {}
    for {set i 1} {$i <= $n} {incr i} {
        set view [schPageUtils::getPageId $info $i]
        set c [string first : $view]
        lappend out [list $view [expr {$c < 0 ? $view : [string range $view [expr {$c + 1}] end]}]]
    }
    return $out
}

# Instance item ids on the active page, as a dict spath -> item.
proc ss_pageInsts {pgId instType} {
    set out [dict create]
    foreach item [sch::dbGetPageItems $pgId] {
        if {[catch {sch::dbGetType $item} ty] || $ty != $instType} { continue }
        if {[catch {sch::dbGetSPath $item} sp] || $sp eq ""} { continue }
        dict set out $sp $item
    }
    return $out
}

# Returns a list of instance dicts {view spath page ref sub pn value}.
proc ss_indexDesign {statVar} {
    upvar 1 $statVar st
    set instType [ss_instType]
    set out {}
    foreach pg [ss_pages] {
        lassign $pg view name
        openItem $view SCH PAGE
        incr st(pages)
        dict for {sp item} [ss_pageInsts [sch::dbGetActivePage] $instType] {
            set ref [ss_refdes $sp]
            if {$ref eq ""} { continue }   ;# power symbol / unpackaged
            lappend out [dict create view $view spath $sp page $name ref $ref \
                sub [ss_prop $sp $::SS_PROP] pn [ss_prop $sp PART_NUMBER] \
                value [ss_prop $sp VALUE]]
        }
        catch {closeItem $view}
    }
    return $out
}

# Writes SUB for every row with an action, page by page. Each part is selected
# alone, the selection is confirmed, the write is read back while the page is
# open, and the page is saved before it is closed.
proc ss_apply {rowsVar statVar} {
    upvar 1 $rowsVar rows
    upvar 1 $statVar st
    set prop $::SS_PROP
    set instType [ss_instType]
    set byView [dict create]
    set i 0
    foreach row $rows {
        if {[dict get $row action] ne "NONE"} { dict lappend byView [dict get $row view] $i }
        incr i
    }
    dict for {view idxs} $byView {
        openItem $view SCH PAGE
        set pgId  [sch::dbGetActivePage]
        set items [ss_pageInsts $pgId $instType]
        set wrote 0
        foreach i $idxs {
            set row [lindex $rows $i]
            set sp  [dict get $row spath]
            set exp [dict get $row exp]
            if {![dict exists $items $sp]} {
                dict set row result "FAILED: part not found on its page"
            } else {
                set item [dict get $items $sp]
                selectObject none
                catch {sch::dbSelectObjectById $item $::sch::DBTrue}
                set sel {}
                catch {set sel [sch::dbGetSelectedItems $pgId]}
                if {$sel ne [list $item]} {
                    dict set row result "FAILED: could not select the part"
                } elseif {[catch {
                    if {[dict get $row action] eq "CHANGE"} { deleteProp -name $prop }
                    addProp -name $prop -value $exp -type 0 -display valOnly
                } err]} {
                    dict set row result "FAILED: $err"
                } else {
                    incr wrote
                    set now [ss_prop $sp $prop]
                    dict set row result [expr {$now eq $exp ? "Done" :
                        "FAILED: SUB is '$now' after writing"}]
                }
                selectObject none
            }
            lset rows $i $row
            ss_log "  [dict get $row ref]: [dict get $row action] SUB=$exp -> [dict get $row result]"
        }
        if {$wrote} {
            saveAll
            incr st(saves)
        }
        catch {closeItem $view}
    }
}

proc ss_run {cpm sdax mode} {
    ss_log "variant data: $sdax"
    lassign [ss_readSdaxFile $sdax variant.dat] design text
    set var [ss_parseVariant $text]
    ss_log "[dict get $var stamp]; [dict size [dict get $var fn]] parts in variant.dat"

    catch {cps::setSuppressDialog 1}
    ss_log "opening $cpm"
    openProject $cpm 1
    after 2000
    set amode ""
    catch {set amode [cps::getAutomationMode]}
    catch {cps::setAutomationMode $::cps::eCPS_AUTOMATION_ENABLED}
    sch::enterBatchMode
    try {
        ss_checkFlat
        array set st {pages 0 saves 0}
        set insts [ss_indexDesign st]
        ss_log "indexed $st(pages) pages, [llength $insts] parts with a refdes"
        set rows [ss_plan $insts [dict get $var fn]]
        if {$mode eq "apply"} {
            ss_apply rows st
            ss_log "saved $st(saves) page(s)"
        } else {
            set i 0
            foreach row $rows {
                if {[dict get $row action] ne "NONE"} {
                    lset rows $i [dict replace $row result "Not written (check)"]
                }
                incr i
            }
        }
    } finally {
        sch::leaveBatchMode
        if {$amode ne ""} { catch {cps::setAutomationMode $amode} }
    }

    set meta [list Design $design Mode [expr {$mode eq "apply" ? "Apply" : "Check"}] \
        "Run time" [clock format [clock seconds] -format {%Y-%m-%d %H:%M:%S}] \
        Project $cpm "Variant data" $sdax "Variant saved" [dict get $var stamp] \
        "Pages scanned" $st(pages) "Parts with a refdes" [llength $insts] \
        Rule "NI -> SUB=NP; NI_MP -> SUB=POP8; neither -> no SUB (reported only)"]
    ss_writeTsv [file join $::SS_WORK result.tsv] $meta $rows
}

# Ends System Capture. ASC replaces `exit` (init.tcl, cpAppT::exitOverride):
# it calls cps::exitApp and ends the process at once only in automation mode,
# so after a -tclfile run a plain `exit` can leave syscap open (seen on 25.1).
# Do what that override does in automation mode; _exit is Tcl's own exit.
proc ss_quit {} {
    catch {cps::setAutomationMode $::cps::eCPS_AUTOMATION_ENABLED}
    catch {cps::exitApp 0}
    if {[llength [info commands ::_exit]]} { ::_exit 0 }
    exit
}

proc ss_job {cpm sdax mode workDir} {
    set ::SS_WORK $workDir
    set status error
    set msg ""
    try {
        ss_run $cpm $sdax $mode
        set status ok
    } on error {e opts} {
        set msg $e
        ss_log "ERROR $e"
        ss_log [dict get $opts -errorinfo]
    } finally {
        set f [open [file join $workDir status.txt] w]
        fconfigure $f -encoding utf-8
        puts $f $status
        puts $f $msg
        close $f
        catch {sch::closeProject}
        ss_log "closed; exiting System Capture"
        ss_quit
    }
}
