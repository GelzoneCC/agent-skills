# test_offline.tcl -- tests SUB Sync without System Capture.
#
#     <Cadence>/SPB_25.1/tools/bin/tclsh.exe tests/test_offline.tcl ?-dist? ?scratchDir?
#
# Runs on ASC's own tclsh (8.6.5). Unit tests cover core.tcl. End-to-end tests
# run the real driver -- src/main.tcl under this tclsh, or with -dist the built
# dist/SubSync.exe (freewrap, Tcl 8.6.13) -- with env SUB_SYNC_SYSCAP pointing
# at tests/fake_syscap.tcl, a stand-in for System Capture over a fake design
# built from each sample's saved part list (pstxprt.dat). The sample .sdax
# files under data/ are only read.

set here [file dirname [file normalize [info script]]]
set root [file dirname $here]
set data [file join $root data {BOM test}]
set goodCpm  [file join $data sas_expander_dc_20261028 sas_expander_dc_20261028.cpm]
set issueCpm [file join $data {test issue} sas_expander_dc_20261028 sas_expander_dc_20261028.cpm]
set useDist  [expr {"-dist" in $argv}]
set argv     [lsearch -all -inline -not -exact $argv -dist]
set scratch  [expr {[llength $argv] ? [lindex $argv 0] : [file join $::env(TEMP) sub_sync_test]}]
file delete -force $scratch
file mkdir $scratch
set tclsh [info nameofexecutable]
set driver [expr {$useDist ? [list [file join $root dist SubSync.exe]]
                           : [list $tclsh [file join $root src main.tcl]]}]

source [file join $root src core.tcl]

# ---- assertions ------------------------------------------------------------------
set ::pass 0
set ::fail 0
proc eq {name got want} {
    if {$got eq $want} { incr ::pass; return }
    incr ::fail
    puts "FAIL: $name\n  got:  $got\n  want: $want"
}
proc ok {name cond} { eq $name [uplevel 1 [list expr $cond]] 1 }

# ==== 1. rule ======================================================================
eq "classify NI, no SUB"        [ss_classify {NI} ""]       {MISSING NP ADD}
eq "classify NI_MP, SUB=NP"     [ss_classify {NI_MP} NP]    {WRONG POP8 CHANGE}
eq "classify none, SUB=POP8"    [ss_classify {} POP8]       {EXTRA {} NONE}
eq "classify NI+NI_MP"          [ss_classify {NI NI_MP} ""] {CONFLICT NP/POP8 NONE}
eq "classify 43EE only, no SUB" [ss_classify {43EE} ""]     {OK {} NONE}
eq "classify NI+43EE, SUB=NP"   [ss_classify {NI 43EE} NP]  {OK NP NONE}
eq "classify 43EE, SUB=NP"      [ss_classify {43EE} NP]     {EXTRA {} NONE}

# ==== 2. variant.dat parser ==========================================================
set txt "FILE_TYPE=EXPANDEDPARTLIST;\r\n{ Variant Editor run on 10:59:32 Friday, November 13, 2026 }\r\n"
append txt "DIRECTIVES\r\n FCTN_DEF_NI = '' ;\r\nEND_DIRECTIVES;\r\n\r\n"
append txt "PART_NAME\r\n r1 'RES,SD1':\r\n;\r\n\r\nSECTION_NUMBER 1\r\n '@a:\\I1\\':\r\n"
append txt " C_PATH='@a:\\I1\\',\r\n FCTN_0_NI='';\r\n\r\n"
append txt "PART_NAME\r\n U2 'IC,SA2':\r\n;\r\n\r\nSECTION_NUMBER 1\r\n C_PATH='@a:\\I2\\',\r\n FCTN_0_N~\r\nI_MP='';\r\n"
append txt "SECTION_NUMBER 2\r\n C_PATH='@a:\\I3\\',\r\n FCTN_0_NI_MP='',\r\n FCTN_1_43EE='';\r\n\r\n"
append txt "PART_NAME\r\n C3 'CAP,SE3':\r\n;\r\n\r\nSECTION_NUMBER 1\r\n C_PATH='@a:\\I4\\';\r\n"
set v [ss_parseVariant $txt]
eq "parse stamp"     [dict get $v stamp] "Variant Editor run on 10:59:32 Friday, November 13, 2026"
eq "parse functions" [dict get $v fn] {R1 NI U2 {NI_MP 43EE} C3 {}}

# ==== 3. reading the real .sdax ========================================================
set goodSdax  [ss_sdaxOfCpm $goodCpm]
set issueSdax [ss_sdaxOfCpm $issueCpm]
proc t_sig {p} { list [file size $p] [file mtime $p] }
set good0  [t_sig $goodSdax]
set issue0 [t_sig $issueSdax]
lassign [ss_readSdaxFile $goodSdax variant.dat] design vtext
set v [ss_parseVariant $vtext]
array set nf {}
dict for {ref fns} [dict get $v fn] { foreach f $fns { incr nf($f) } }
eq "design name"      $design sas_expander_dc_20261028
eq "parts in variant" [dict size [dict get $v fn]] 1115
eq "function sizes"   [list $nf(NI) $nf(NI_MP) $nf(43EE)] {137 12 3}
eq "variant stamp"    [string match "Variant Editor run on *2026" [dict get $v stamp]] 1

# ==== fake design ======================================================================
# Returns a list of {refdes props} per part section in pstxprt.dat.
proc t_parsePst {text} {
    set text [string map [list "\r" "" "~\n" ""] $text]
    set out {}
    set ref ""
    set wantRef 0
    set cur ""
    set inSec 0
    foreach line [split $text \n] {
        if {$line eq "PART_NAME" || [string match SECTION_NUMBER* $line]} {
            if {$inSec} { lappend out [list $ref $cur] }
            set cur ""
            set inSec   [expr {$line ne "PART_NAME"}]
            set wantRef [expr {!$inSec}]
            continue
        }
        if {$wantRef} {
            if {[regexp {^\s*(\S+)\s+'} $line -> ref]} { set wantRef 0 }
            continue
        }
        if {$inSec && [regexp {^\s*([A-Z_0-9]+)='(.*)'[,;]$} $line -> k v]} {
            dict set cur $k $v
        }
    }
    if {$inSec} { lappend out [list $ref $cur] }
    return $out
}

# Fake design state for fake_syscap.tcl, from a project's pstxprt.dat.
proc t_state {cpm} {
    lassign [ss_readSdaxFile [ss_sdaxOfCpm $cpm] pstxprt.dat] design text
    set insts [dict create]
    set pages [dict create]
    set n 0
    foreach sec [t_parsePst $text] {
        lassign $sec ref props
        set id "db:[incr n]"
        set name "?"
        regexp {\\(page[^\\]*)_i\d+\\} [dict get $props P_PATH] -> name
        set view "@worklib.$design\(sch_1\):$name"
        set p [dict create LOCATION $ref]
        foreach k {SUB PART_NUMBER VALUE} {
            if {[dict exists $props $k]} { dict set p $k [dict get $props $k] }
        }
        dict set insts $id [list [dict get $props C_PATH] $ref $p]
        dict lappend pages $view $id
    }
    # Items the index must skip: a wire, and a power symbol with no refdes.
    set first [lindex [dict keys $pages] 0]
    dict lappend pages $first db:wire db:pwr
    dict set insts db:pwr [list @pwr "" [dict create VALUE GND]]
    set pl {}
    dict for {view ids} $pages {
        lappend pl [list $view [string range $view [expr {[string first : $view] + 1}] end] $ids]
    }
    return [dict create cpm $cpm design $design cells [list $design] extraCellPages {} \
        behavior normal unselectable {} pages $pl insts $insts]
}

proc t_saveState {name state} {
    set p [file join $::scratch $name.state]
    set f [open $p w]
    fconfigure $f -encoding utf-8
    puts -nonewline $f $state
    close $f
    return $p
}
proc t_loadState {path} {
    set f [open $path r]
    fconfigure $f -encoding utf-8
    set s [read $f]
    close $f
    return $s
}
proc t_idOf {state ref} {
    dict for {id d} [dict get $state insts] { if {[lindex $d 1] eq $ref} { return $id } }
    error "no instance $ref"
}
proc t_sub {state ref} {
    set props [lindex [dict get $state insts [t_idOf $state $ref]] 2]
    expr {[dict exists $props SUB] ? [dict get $props SUB] : "-"}
}
proc t_setSub {stateVar ref value} {
    upvar 1 $stateVar s
    set id [t_idOf $s $ref]
    lassign [dict get $s insts $id] sp r props
    dict set props SUB $value
    dict set s insts $id [list $sp $r $props]
}

# ==== driver runs ===========================================================================
# Runs the driver with the fake ASC. Returns a dict: code json out log.
proc t_drive {stateFile args} {
    set log [file join $::scratch fake.log]
    file delete $log
    set ::env(SUB_SYNC_SYSCAP)     [list $::tclsh [file join $::here fake_syscap.tcl]]
    set ::env(SUB_SYNC_FAKE_STATE) $stateFile
    set ::env(SUB_SYNC_FAKE_LOG)   $log
    set ::env(SUB_SYNC_GRACE_SEC)  3
    set ::env(TEMP)                $::scratch   ;# work folders kept on error land here
    set code 0
    if {[catch {exec {*}$::driver {*}$args 2>@1} out opts]} {
        set ec [dict get $opts -errorcode]
        set code [expr {[lindex $ec 0] eq "CHILDSTATUS" ? [lindex $ec 2] : -1}]
    }
    set logText ""
    if {[file exists $log]} {
        set f [open $log r]
        set logText [read $f]
        close $f
    }
    # exec appends "child process exited abnormally" on a non-zero exit, so
    # take the last line that is a JSON object.
    set json [lindex [lsearch -all -inline -glob [split $out \n] "\{*"] end]
    return [dict create code $code json $json out $out log $logText]
}
# A string or list field of the JSON line.
proc j {r key} {
    set json [dict get $r json]
    if {[regexp [format {"%s":"((?:[^"\\]|\\.)*)"} $key] $json -> v]} {
        return [string map {\\\\ \\ \\\" \"} $v]
    }
    if {[regexp [format {"%s":\[([^\]]*)\]} $key] $json -> v]} {
        return [lmap x [split $v ,] {string trim $x \"}]
    }
    return "<no $key>"
}
proc jcount {r status} {
    if {[regexp [format {"%s":([0-9]+)} $status] [dict get $r json] -> n]} { return $n }
    return "<no count $status>"
}
proc t_logCount {r pattern} { llength [lsearch -all -regexp [split [dict get $r log] \n] $pattern] }
proc t_logLines {r pattern} { lsearch -all -inline -regexp [split [dict get $r log] \n] $pattern }

# The cells of one sheet, as rows of 10 texts (empty cells included).
proc t_sheet {xlsx sheet} {
    set name xl/worksheets/$sheet.xml
    set ents [ss_zipEntries $xlsx]
    set xml [encoding convertfrom utf-8 [ss_zipReadBytes $xlsx $name [dict get $ents $name]]]
    set rows {}
    # \d+? not \d+: in Tcl the first quantifier sets the whole RE's greediness.
    foreach {- rowXml} [regexp -all -inline {<row r="\d+?">(.*?)</row>} $xml] {
        set cells [lrepeat 10 ""]
        foreach c [lrange [split [string map [list "<c " \x01] $rowXml] \x01] 1 end] {
            regexp {^r="([A-Z]+)} $c -> col
            set t ""
            regexp {<t[^>]*>([^<]*)</t>} $c -> t
            regexp {<v>([^<]*)</v>} $c -> t
            lset cells [expr {[scan $col %c] - 65}] \
                [string map {&lt; < &gt; > &quot; \" &amp; &} $t]
        }
        lappend rows $cells
    }
    return $rows
}
proc t_row {det ref} {
    foreach row $det { if {[lindex $row 0] eq $ref} { return $row } }
    return {}
}

set out [file join $scratch out]
set R31 {R3156 R3174 R3175 R3176}
set ALL {OK MISSING WRONG EXTRA CONFLICT NOT_IN_DESIGN NOT_IN_VARIANT}

# ==== 4. arguments and input =====================================================================
set r [t_drive ""]
eq "no args: exit 1 + error" [list [dict get $r code] [j $r status]] {1 error}
set r [t_drive "" $goodCpm fix $out]
eq "bad mode: exit 1" [list [dict get $r code] [string match "mode must be*" [j $r message]]] {1 1}
set r [t_drive "" [file join $scratch nope.cpm] check $out]
eq "missing .cpm: exit 1" [dict get $r code] 1
file mkdir [file join $scratch nosdax]
close [open [file join $scratch nosdax x.cpm] w]
set r [t_drive "" [file join $scratch nosdax x.cpm] check $out]
eq "no .sdax: exit 1" [list [dict get $r code] [string match "design archive not found*" [j $r message]]] {1 1}
set r [t_drive "" $goodCpm check $out -timeout abc]
eq "bad -timeout: exit 1" [dict get $r code] 1

# ==== 5. good sample, check ======================================================================
set goodState [t_saveState good [t_state $goodCpm]]
set r [t_drive $goodState $goodCpm check $out]
eq "good: exit 0"     [dict get $r code] 0
eq "good: status"     [list [j $r status] [j $r mode] [j $r design]] {ok check sas_expander_dc_20261028}
eq "good: counts"     [lmap x $ALL {jcount $r $x}] {149 0 0 4 0 0 0}
eq "good: failed"     [j $r failed] {}
eq "good: no writes"  [t_logCount $r {^(addProp|deleteProp|saveAll)}] 0
eq "good: open/close/exit" [lmap p {^openProject ^closeProject ^exit$} {t_logCount $r $p}] {1 1 1}
eq "good: dialogs off" [t_logCount $r {^setSuppressDialog 1}] 1
eq "good: ASC exited by itself" [list [t_logCount $r {^exitApp}] [j $r message]] {1 {}}
eq "good: batch balanced" [t_logCount $r {^batch-unbalanced}] 0
set xlsx [j $r report]
ok "good: report exists" {[file exists $xlsx]}
set det [t_sheet $xlsx sheet2]
eq "good: detail rows" [llength $det] 154
eq "good: header"      [lindex $det 0] {RefDes Page {Part Number} Value Function {Current SUB} {Expected SUB} Status Action Result}
eq "good: EXTRA first" [lmap row [lrange $det 1 4] {list [lindex $row 0] [lindex $row 5] [lindex $row 7]}] \
    {{R3156 POP8 EXTRA} {R3174 POP8 EXTRA} {R3175 POP8 EXTRA} {R3176 POP8 EXTRA}}
set sum [t_sheet $xlsx sheet1]
eq "good: summary counts" [lmap x $ALL {lindex [t_row $sum $x] 1}] {149 0 0 4 0 0 0}
eq "good: summary meaning" [lindex [t_row $sum EXTRA] 2] \
    "\u4e0d\u5728 NI / NI_MP\uff0c\u4f46\u6709 SUB \u2192 \u50c5\u5217\u51fa\uff0c\u4e0d\u4fee\u6539"
eq "good: work folder deleted" [j $r workDir] {}

# ==== 6. issue sample: check, apply, check ==========================================================
set issueState [t_saveState issue [t_state $issueCpm]]
set r [t_drive $issueState $issueCpm check $out]
eq "issue check: exit 0" [dict get $r code] 0
eq "issue check: counts" [lmap x {OK MISSING EXTRA} {jcount $r $x}] {144 5 4}
set det [t_sheet [j $r report] sheet2]
eq "issue check: MISSING rows" [lmap row [lrange $det 1 5] {list [lindex $row 0] [lindex $row 6] [lindex $row 9]}] \
    {{C466 POP8 {Not written (check)}} {R197 NP {Not written (check)}} {R211 POP8 {Not written (check)}} {R285 NP {Not written (check)}} {R286 NP {Not written (check)}}}

set r [t_drive $issueState $issueCpm apply $out]
eq "issue apply: exit 0"  [dict get $r code] 0
eq "issue apply: mode"    [j $r mode] apply
eq "issue apply: writes"  [lsort [t_logLines $r {^(addProp|deleteProp)}]] \
    {{addProp C466 SUB POP8 0 valOnly} {addProp R197 SUB NP 0 valOnly} {addProp R211 SUB POP8 0 valOnly} {addProp R285 SUB NP 0 valOnly} {addProp R286 SUB NP 0 valOnly}}
eq "issue apply: one save per page" [t_logCount $r {^saveAll}] 2
set det [t_sheet [j $r report] sheet2]
eq "issue apply: results" [lsort -unique [lmap row [lrange $det 1 5] {lindex $row 9}]] Done
eq "issue apply: EXTRA not written" [lmap row [lrange $det 6 9] {list [lindex $row 0] [lindex $row 8] [lindex $row 9]}] \
    {{R3156 NONE {}} {R3174 NONE {}} {R3175 NONE {}} {R3176 NONE {}}}
set st [t_loadState $issueState]
eq "issue apply: saved SUB" [lmap ref {R197 C466 R3156} {t_sub $st $ref}] {NP POP8 POP8}

set r [t_drive $issueState $issueCpm check $out]
eq "issue re-check: counts" [lmap x {OK MISSING WRONG EXTRA} {jcount $r $x}] {149 0 0 4}

# ==== 7. WRONG, CONFLICT, NOT_IN_*, failed selection ==================================================
# A scratch project with a folder-shaped .sdax whose variant also puts C466 in
# NI. Design: R213 (NI_MP) carries NP, R208 is gone, R9999 is not in the
# variant, R197 cannot be selected.
set edge [file join $scratch edge]
set vdir [file join $edge logic sas_expander_dc_20261028.sdax worklib $design variant]
file mkdir $vdir
set edgeCpm [file join $edge sas_expander_dc_20261028.cpm]
close [open $edgeCpm w]
set vt [string map {"\r" ""} $vtext]
set i [string first "\nPART_NAME\n C466 " $vt]
set k [string first "FCTN_0_NI_MP=''" $vt $i]
set f [open [file join $vdir variant.dat] w]
fconfigure $f -encoding iso8859-1 -translation lf
puts -nonewline $f [string replace $vt $k [expr {$k + 14}] "FCTN_0_NI_MP='',\n FCTN_1_NI=''"]
close $f
set s [t_state $issueCpm]
dict set s cpm $edgeCpm
t_setSub s R213 NP
set r208 [t_idOf $s R208]
dict set s pages [lmap pg [dict get $s pages] {
    lassign $pg view name ids
    list $view $name [lsearch -all -inline -not -exact $ids $r208]
}]
dict set s insts db:new [list @new R9999 [dict create LOCATION R9999 SUB NP]]
set pg0 [lindex [dict get $s pages] 0]
dict set s pages [lreplace [dict get $s pages] 0 0 [list {*}[lrange $pg0 0 1] [concat [lindex $pg0 2] db:new]]]
dict set s unselectable R197
set edgeState [t_saveState edge $s]
set r [t_drive $edgeState $edgeCpm apply $out]
eq "edge: exit 3 (failed write)" [dict get $r code] 3
eq "edge: failed list" [j $r failed] R197
eq "edge: counts" [lmap x {MISSING WRONG EXTRA CONFLICT NOT_IN_DESIGN NOT_IN_VARIANT} {jcount $r $x}] {4 1 4 1 1 1}
set det [t_sheet [j $r report] sheet2]
eq "edge: R213 fixed"    [lrange [t_row $det R213] 5 9] {NP POP8 WRONG CHANGE Done}
eq "edge: R197 failed"   [lindex [t_row $det R197] 9] {FAILED: could not select the part}
eq "edge: C466 conflict" [lrange [t_row $det C466] 6 8] {NP/POP8 CONFLICT NONE}
eq "edge: R208 / R9999"  [list [lindex [t_row $det R208] 7] [lindex [t_row $det R9999] 7]] {NOT_IN_DESIGN NOT_IN_VARIANT}
set st [t_loadState $edgeState]
eq "edge: saved SUB" [lmap ref {R213 R197 C466 R9999 R285} {t_sub $st $ref}] {POP8 - - NP NP}
eq "edge: delete before add" [t_logLines $r {R213}] {{deleteProp R213 SUB} {addProp R213 SUB POP8 0 valOnly}}

# ==== 8. ASC failures =======================================================================
set s [t_state $goodCpm]
dict lappend s cells blockcell
dict set s extraCellPages {page1}
set r [t_drive [t_saveState hier $s] $goodCpm check $out]
eq "hierarchical: exit 2" [list [dict get $r code] [string match "*hierarchical design*" [j $r message]]] {2 1}
eq "hierarchical: ASC still exits" [lmap p {^closeProject ^exit$} {t_logCount $r $p}] {1 1}

set s [t_state $goodCpm]
dict set s behavior openfail
set r [t_drive [t_saveState openfail $s] $goodCpm check $out]
eq "open fails: exit 2" [list [dict get $r code] [string match "*cannot open project*" [j $r message]]] {2 1}
eq "open fails: ASC still exits" [t_logCount $r {^exit$}] 1
ok "open fails: work folder kept" {[file exists [file join [j $r workDir] job.log]]}

dict set s behavior noresult
set r [t_drive [t_saveState noresult $s] $goodCpm check $out -timeout 0.05]
eq "no result: exit 2" [list [dict get $r code] [string match "*without a result*" [j $r message]]] {2 1}

dict set s behavior noexit
set r [t_drive [t_saveState noexit $s] $goodCpm check $out]
eq "no exit: result kept, ASC stopped" [list [dict get $r code] [j $r status] [jcount $r EXTRA] \
    [string match "*did not exit; it was stopped*" [j $r message]]] {0 ok 4 1}

dict set s behavior hang
set t0 [clock seconds]
set r [t_drive [t_saveState hang $s] $goodCpm check $out -timeout 0.05]
eq "hang: exit 2 on timeout" [list [dict get $r code] [string match "*did not finish within the timeout*" [j $r message]]] {2 1}
ok "hang: stopped quickly" {[clock seconds] - $t0 < 30}

# ==== 9. inputs untouched ======================================================================
eq "good .sdax unchanged"  [t_sig $goodSdax] $good0
eq "issue .sdax unchanged" [t_sig $issueSdax] $issue0

puts "\n$::pass passed, $::fail failed"
exit [expr {$::fail ? 1 : 0}]
