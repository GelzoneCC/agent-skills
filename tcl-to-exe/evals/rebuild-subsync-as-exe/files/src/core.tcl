# core.tcl -- SUB Sync logic that needs no ASC. Sourced by main.tcl (the
# SubSync.exe driver) and by asc_job.tcl (inside System Capture).
#
# The variant is the source of truth:
#     part in function NI      ->  SUB = NP
#     part in function NI_MP   ->  SUB = POP8
#     part in neither          ->  no SUB expected (an existing one is only reported)
# Other functions (43EE, 45EE, ...) are ignored.
#
# Pure ASCII on purpose: `source` decodes with the system encoding.

# Fixed rule (Dell): function -> SUB value.
set ::SS_RULES {NI NP NI_MP POP8}
set ::SS_PROP  SUB
# Report columns: row-dict key and header.
set ::SS_COLS  {ref page pn value fns sub exp status action result}
set ::SS_HEADS {RefDes Page {Part Number} Value Function {Current SUB}
                {Expected SUB} Status Action Result}


# ---- reading the .sdax (a zip archive) --------------------------------------
# Tcl 8.6 has zlib but no zip support, so the archive is read directly: the
# central directory gives each entry's offset, and the entry is inflated. Only
# the needed bytes are read; the .sdax is ~70 MB and is never written.
# `binary scan` fields are space-separated: Tcl 8.6.5 misreads "iuiususu".

# Returns a dict: entry name -> {method compressedSize size localHeaderOffset}
proc ss_zipEntries {path} {
    set f [open $path rb]
    try {
        set fsize [file size $path]
        set tail  [expr {min($fsize, 65557)}]
        seek $f [expr {$fsize - $tail}]
        set buf [read $f $tail]
        set i [string last "PK\x05\x06" $buf]
        if {$i < 0} { error "$path is not a zip archive" }
        binary scan $buf @[expr {$i + 10}]su total
        binary scan $buf "@[expr {$i + 12}] iu iu" cdSize cdOff
        seek $f $cdOff
        set cd [read $f $cdSize]
    } finally {
        close $f
    }
    set out [dict create]
    set p 0
    for {set k 0} {$k < $total} {incr k} {
        if {[string range $cd $p [expr {$p + 3}]] ne "PK\x01\x02"} {
            error "corrupt zip central directory in $path"
        }
        binary scan $cd @[expr {$p + 10}]su method
        binary scan $cd "@[expr {$p + 20}] iu iu su su su" csize usize nlen xlen clen
        binary scan $cd @[expr {$p + 42}]iu loff
        set name [string range $cd [expr {$p + 46}] [expr {$p + 45 + $nlen}]]
        dict set out $name [list $method $csize $usize $loff]
        set p [expr {$p + 46 + $nlen + $xlen + $clen}]
    }
    return $out
}

# Returns the raw bytes of one entry.
proc ss_zipReadBytes {path name entry} {
    lassign $entry method csize usize loff
    set f [open $path rb]
    try {
        seek $f $loff
        set h [read $f 30]
        if {[string range $h 0 3] ne "PK\x03\x04"} {
            error "corrupt zip entry $name in $path"
        }
        binary scan $h "@26 su su" nlen xlen
        seek $f [expr {$loff + 30 + $nlen + $xlen}]
        set data [read $f $csize]
    } finally {
        close $f
    }
    switch -- $method {
        0       { return $data }
        8       { return [zlib inflate $data] }
        default { error "$name in $path uses unsupported zip method $method" }
    }
}

# Returns the contents of one entry, decoded as ISO-8859-1 (lossless).
proc ss_zipRead {path name entry} {
    return [encoding convertfrom iso8859-1 [ss_zipReadBytes $path $name $entry]]
}

# Reads <design>/variant/<file> from the .sdax, which is normally a zip file
# but is also accepted as a folder. Returns {design text}.
proc ss_readSdaxFile {sdax file} {
    if {[file isdirectory $sdax]} {
        set names {}
        foreach p [glob -nocomplain -directory $sdax -type f worklib/*/variant/$file] {
            lappend names [string range $p [string length $sdax/] end]
        }
    } else {
        set ents  [ss_zipEntries $sdax]
        set names [lsearch -all -inline -glob [dict keys $ents] worklib/*/variant/$file]
    }
    if {[llength $names] > 1} {
        # Several designs in the archive: take the one named like the .sdax.
        set want "worklib/[file rootname [file tail $sdax]]/variant/$file"
        set names [lsearch -all -inline -exact -nocase $names $want]
    }
    if {[llength $names] != 1} {
        error "cannot find worklib/<design>/variant/$file in $sdax"
    }
    set name   [lindex $names 0]
    set design [lindex [split $name /] 1]
    if {[file isdirectory $sdax]} {
        set f [open [file join $sdax $name] r]
        fconfigure $f -encoding iso8859-1
        set text [read $f]
        close $f
    } else {
        set text [ss_zipRead $sdax $name [dict get $ents $name]]
    }
    return [list $design $text]
}

# The .sdax of a project: <cpm folder>/logic/<cpm name>.sdax
proc ss_sdaxOfCpm {cpm} {
    return [file join [file dirname $cpm] logic "[file rootname [file tail $cpm]].sdax"]
}


# ---- variant.dat ------------------------------------------------------------
# Layout (one block per part; `~` at a line end continues the line):
#
#     PART_NAME
#      R213 'COMPAL_RES_0402-0,5%,1/16W,SD02800003Q,SD02800003Q':
#     ;
#     SECTION_NUMBER 1
#      '@worklib.<design>(tbl_1):\I29984\':
#      C_PATH='@worklib.<design>(tbl_1):\I29984\',
#      FCTN_0_NI_MP='';
#
# Returns a dict:
#   stamp -> "Variant Editor run on <time>" (when the variant was last saved)
#   fn    -> dict REFDES -> list of function names (empty list = no function)
proc ss_parseVariant {text} {
    set text [string map [list "\r" "" "~\n" ""] $text]
    set stamp ""
    regexp {\{\s*(Variant Editor run on[^\}]*?)\s*\}} $text -> stamp
    set fn  [dict create]
    set ref ""
    set wantRef 0
    foreach line [split $text \n] {
        if {$line eq "PART_NAME"} {
            set wantRef 1
            continue
        }
        if {$wantRef} {
            if {[regexp {^\s*(\S+)\s+'} $line -> r]} {
                set ref [string toupper $r]
                if {![dict exists $fn $ref]} { dict set fn $ref {} }
                set wantRef 0
            }
            continue
        }
        if {$ref ne "" && [regexp {^\s*FCTN_\d+_([^=\s]+)\s*=} $line -> f]} {
            if {$f ni [dict get $fn $ref]} { dict lappend fn $ref $f }
        }
    }
    return [dict create stamp $stamp fn $fn]
}


# ---- the rule ----------------------------------------------------------------
# Returns {status expected action} for a part with functions $fns and current
# SUB $cur. Status: OK MISSING WRONG EXTRA CONFLICT.
proc ss_classify {fns cur} {
    set want {}
    foreach {f v} $::SS_RULES {
        if {$f in $fns} { lappend want $v }
    }
    if {[llength $want] > 1} {
        # In NI and NI_MP at once: the variant itself is contradictory.
        return [list CONFLICT [join $want /] NONE]
    }
    set exp [lindex $want 0]
    if {$cur eq $exp} { return [list OK      $exp NONE]   }
    if {$exp eq ""}   { return [list EXTRA   $exp NONE]   }   ;# report only
    if {$cur eq ""}   { return [list MISSING $exp ADD]    }
    return [list WRONG $exp CHANGE]
}


# ---- plan ---------------------------------------------------------------------
# insts: list of dicts {view spath page ref sub pn value}, one per instance.
# fn: refdes -> functions, from ss_parseVariant.
# Returns one row per instance worth reporting, plus rows for parts that exist
# only in the variant or only in the design. A row is the instance dict plus
# fns exp status action result.
proc ss_plan {insts fn} {
    set rows {}
    set seen [dict create]
    foreach in $insts {
        set ref [dict get $in ref]
        dict set seen $ref 1
        set cur [dict get $in sub]
        set row [dict merge $in [dict create fns "" exp "" status "" action NONE result ""]]
        if {![dict exists $fn $ref]} {
            # Not in variant.dat: usually a part added after the last save.
            dict set row status NOT_IN_VARIANT
            lappend rows $row
            continue
        }
        set fns [dict get $fn $ref]
        lassign [ss_classify $fns $cur] status exp action
        if {$status eq "OK" && $cur eq ""} { continue }   ;# no function, no SUB
        dict set row fns    [join $fns +]
        dict set row exp    $exp
        dict set row status $status
        dict set row action $action
        lappend rows $row
    }
    dict for {ref fns} $fn {
        if {[dict exists $seen $ref]} { continue }
        lassign [ss_classify $fns ""] status exp action
        if {$exp eq ""} { continue }   ;# no NI / NI_MP: nothing expected
        lappend rows [dict create view "" spath "" page "" ref $ref sub "" pn "" \
            value "" fns [join $fns +] exp $exp status NOT_IN_DESIGN \
            action NONE result ""]
    }
    return $rows
}


# ---- result file ----------------------------------------------------------------
# TSV: "#key<TAB>value" lines, a header row, then one row per part. UTF-8.
proc ss_clean {s} { return [string map [list "\t" " " "\r" " " "\n" " "] $s] }

proc ss_writeTsv {path meta rows} {
    set f [open $path w]
    fconfigure $f -encoding utf-8 -translation lf
    foreach {k v} $meta { puts $f "#[ss_clean $k]\t[ss_clean $v]" }
    puts $f [join $::SS_HEADS \t]
    foreach r $rows {
        set cols {}
        foreach k $::SS_COLS { lappend cols [ss_clean [dict get $r $k]] }
        puts $f [join $cols \t]
    }
    close $f
}

# Returns {meta rows}: meta as a key/value list, rows as dicts keyed by SS_COLS.
proc ss_readTsv {path} {
    set f [open $path r]
    fconfigure $f -encoding utf-8
    set lines [split [read $f] \n]
    close $f
    set meta {}
    set rows {}
    set header 0
    foreach line $lines {
        if {$line eq ""} { continue }
        set fields [split $line \t]
        if {!$header && [string index $line 0] eq "#"} {
            lappend meta [string range [lindex $fields 0] 1 end] [lindex $fields 1]
        } elseif {!$header} {
            set header 1
        } else {
            set r [dict create]
            foreach k $::SS_COLS v $fields { dict set r $k $v }
            lappend rows $r
        }
    }
    return [list $meta $rows]
}
