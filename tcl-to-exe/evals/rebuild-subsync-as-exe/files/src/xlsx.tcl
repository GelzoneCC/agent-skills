# xlsx.tcl -- writes the SUB Sync report as .xlsx in pure Tcl (zlib only), so
# SubSync.exe needs no Excel library and no Python.
#
#     ss_writeXlsx <path> <meta> <rows>
#
# Summary sheet: run information and a count with a meaning per status.
# Detail sheet: one row per part (SS_HEADS columns), issues first, status
# colours, failed writes in bold red, frozen header row and an autofilter.
#
# Pure ASCII on purpose; the Chinese meanings are \u escapes.

# status, cell style (see ss_xlStyles), meaning for RD
set ::SS_XL_STATUS {
    MISSING        4 "\u5728 NI / NI_MP\uff0c\u4f46\u6c92\u6709 SUB \u2192 \u52a0\u4e0a SUB"
    WRONG          4 "SUB \u503c\u8207 Function \u4e0d\u7b26 \u2192 \u6539\u6210\u61c9\u6709\u503c"
    EXTRA          5 "\u4e0d\u5728 NI / NI_MP\uff0c\u4f46\u6709 SUB \u2192 \u50c5\u5217\u51fa\uff0c\u4e0d\u4fee\u6539"
    CONFLICT       6 "\u540c\u6642\u5728 NI \u8207 NI_MP \u2192 \u4e0d\u8655\u7406\uff0c\u8acb\u5728 Variant Editor \u4fee\u6b63"
    NOT_IN_DESIGN  7 "variant.dat \u6709\u6b64\u96f6\u4ef6\uff0c\u7dda\u8def\u4e0a\u627e\u4e0d\u5230 \u2192 \u4e0d\u8655\u7406"
    NOT_IN_VARIANT 7 "\u7dda\u8def\u4e0a\u6709\u6b64\u96f6\u4ef6\uff0cvariant.dat \u6c92\u6709\uff08\u53ef\u80fd\u672a\u5b58\u6a94\uff09\u2192 \u4e0d\u8655\u7406"
    OK             8 "SUB \u8207 Function \u4e00\u81f4"
}
set ::SS_XL_WIDTHS {10 34 15 12 12 12 13 16 9 30}

# cellXfs: 0 plain, 1 bold, 2 header, 3 title, 4 red fill, 5 yellow fill,
# 6 orange fill, 7 grey fill, 8 green fill, 9 bold red text
proc ss_xlStyles {} {
    set fonts {
        <font><sz val="11"/><name val="Calibri"/></font>
        <font><b/><sz val="11"/><name val="Calibri"/></font>
        <font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font>
        <font><b/><sz val="14"/><name val="Calibri"/></font>
        <font><b/><sz val="11"/><color rgb="FFC00000"/><name val="Calibri"/></font>
    }
    set fills {<fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>}
    foreach c {1F4E78 FFC7CE FFEB9C F4B084 D9D9D9 C6EFCE} {
        append fills "<fill><patternFill patternType=\"solid\"><fgColor rgb=\"FF$c\"/></patternFill></fill>"
    }
    set xfs ""
    foreach {font fill} {0 0  1 0  2 2  3 0  0 3  0 4  0 5  0 6  0 7  4 0} {
        append xfs "<xf numFmtId=\"0\" fontId=\"$font\" fillId=\"$fill\" borderId=\"0\" xfId=\"0\"\
            applyFont=\"1\" applyFill=\"1\"/>"
    }
    return "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\
<styleSheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">\
<fonts count=\"5\">[string trim $fonts]</fonts><fills count=\"8\">$fills</fills>\
<borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders>\
<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>\
<cellXfs count=\"10\">$xfs</cellXfs>\
<cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles>\
</styleSheet>"
}

proc ss_xlEsc {s} {
    regsub -all {[\x00-\x08\x0b\x0c\x0e-\x1f]} $s "" s
    return [string map {& &amp; < &lt; > &gt; \" &quot;} $s]
}

# Column letters for a 1-based column number.
proc ss_xlCol {n} {
    set s ""
    while {$n > 0} {
        set m [expr {($n - 1) % 26}]
        set s [format %c [expr {65 + $m}]]$s
        set n [expr {($n - 1) / 26}]
    }
    return $s
}

# One row of cells. values: list of {value style}. With numbers=1 a value
# made only of digits is written as a number; otherwise everything is text.
proc ss_xlRow {r values {numbers 1}} {
    set x "<row r=\"$r\">"
    set c 0
    foreach v $values {
        lassign $v val style
        incr c
        set ref [ss_xlCol $c]$r
        set s [expr {$style ne "" && $style != 0 ? " s=\"$style\"" : ""}]
        if {$val eq ""} {
            if {$s ne ""} { append x "<c r=\"$ref\"$s/>" }
        } elseif {$numbers && [string is digit -strict $val] && [string length $val] < 15} {
            append x "<c r=\"$ref\"$s><v>$val</v></c>"
        } else {
            append x "<c r=\"$ref\"$s t=\"inlineStr\"><is><t xml:space=\"preserve\">[ss_xlEsc $val]</t></is></c>"
        }
    }
    return "$x</row>"
}

proc ss_xlSheet {rowsXml widths {freeze 0} {filter ""}} {
    set x "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\
<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetViews>"
    if {$freeze} {
        append x "<sheetView workbookViewId=\"0\"><pane ySplit=\"1\" topLeftCell=\"A2\"\
            activePane=\"bottomLeft\" state=\"frozen\"/></sheetView>"
    } else {
        append x "<sheetView workbookViewId=\"0\"/>"
    }
    append x "</sheetViews><cols>"
    set c 0
    foreach w $widths {
        incr c
        append x "<col min=\"$c\" max=\"$c\" width=\"$w\" customWidth=\"1\"/>"
    }
    append x "</cols><sheetData>$rowsXml</sheetData>"
    if {$filter ne ""} { append x "<autoFilter ref=\"$filter\"/>" }
    return "$x</worksheet>"
}

# Writes a zip of {name text ...}; texts are UTF-8 encoded and deflated.
proc ss_xlZip {path files} {
    set t [clock seconds]
    lassign [clock format $t -format {%Y %m %d %H %M %S}] Y mo d H mi S
    scan "$Y $mo $d $H $mi $S" "%d %d %d %d %d %d" Y mo d H mi S
    set dosTime [expr {($H << 11) | ($mi << 5) | ($S / 2)}]
    set dosDate [expr {(($Y - 1980) << 9) | ($mo << 5) | $d}]
    set out ""
    set cd ""
    set n 0
    foreach {name text} $files {
        set data  [encoding convertto utf-8 $text]
        set nameB [encoding convertto utf-8 $name]
        set crc   [zlib crc32 $data]
        set comp  [zlib deflate $data]
        set off   [string length $out]
        set sizes [binary format iii $crc [string length $comp] [string length $data]]
        append out "PK\x03\x04" [binary format sssss 20 0 8 $dosTime $dosDate] $sizes \
            [binary format ss [string length $nameB] 0] $nameB $comp
        append cd "PK\x01\x02" [binary format ssssss 20 20 0 8 $dosTime $dosDate] $sizes \
            [binary format sssssii [string length $nameB] 0 0 0 0 0 $off] $nameB
        incr n
    }
    set eocd "PK\x05\x06[binary format ssssiis 0 0 $n $n [string length $cd] [string length $out] 0]"
    set f [open $path wb]
    puts -nonewline $f "$out$cd$eocd"
    close $f
}

proc ss_writeXlsx {path meta rows} {
    set order [dict create]
    set style [dict create]
    set i 0
    foreach {s st meaning} $::SS_XL_STATUS {
        dict set order $s [incr i]
        dict set style $s $st
    }
    # Issues first, in SS_XL_STATUS order; RefDes in natural order within.
    set keyed {}
    foreach r $rows {
        set s [dict get $r status]
        lappend keyed [list [expr {[dict exists $order $s] ? [dict get $order $s] : 99}] \
            [dict get $r ref] $r]
    }
    set keyed [lsort -integer -index 0 [lsort -dictionary -index 1 $keyed]]
    set count [dict create]
    foreach r $rows { dict incr count [dict get $r status] }

    # Summary
    set x [ss_xlRow 1 [list [list "SUB / Variant consistency report" 3]]]
    set r 2
    foreach {k v} $meta {
        append x [ss_xlRow [incr r] [list [list $k 1] [list $v 0]]]
    }
    incr r
    append x [ss_xlRow [incr r] [list {Status 2} {Count 2} {Meaning 2}]]
    foreach {s st meaning} $::SS_XL_STATUS {
        set n [expr {[dict exists $count $s] ? [dict get $count $s] : 0}]
        append x [ss_xlRow [incr r] [list [list $s $st] [list $n 0] [list $meaning 0]]]
    }
    set summary [ss_xlSheet $x {20 60 60}]

    # Detail
    set x [ss_xlRow 1 [lmap h $::SS_HEADS {list $h 2}]]
    set r 1
    foreach k $keyed {
        set row [lindex $k 2]
        set cells {}
        foreach c $::SS_COLS {
            set v [dict get $row $c]
            set st 0
            if {$c eq "status" && [dict exists $style $v]} { set st [dict get $style $v] }
            if {$c eq "result" && [string match FAILED* $v]} { set st 9 }
            lappend cells [list $v $st]
        }
        append x [ss_xlRow [incr r] $cells 0]   ;# text only: VALUE "0" stays "0"
    }
    set last [ss_xlCol [llength $::SS_COLS]]
    set detail [ss_xlSheet $x $::SS_XL_WIDTHS 1 "A1:$last$r"]

    set ns http://schemas.openxmlformats.org
    set hdr {<?xml version="1.0" encoding="UTF-8" standalone="yes"?>}
    ss_xlZip $path [list \
        {[Content_Types].xml} "$hdr<Types xmlns=\"$ns/package/2006/content-types\">\
<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>\
<Default Extension=\"xml\" ContentType=\"application/xml\"/>\
<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>\
<Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>\
<Override PartName=\"/xl/worksheets/sheet2.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>\
<Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>\
</Types>" \
        _rels/.rels "$hdr<Relationships xmlns=\"$ns/package/2006/relationships\">\
<Relationship Id=\"rId1\" Type=\"$ns/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/>\
</Relationships>" \
        xl/workbook.xml "$hdr<workbook xmlns=\"$ns/spreadsheetml/2006/main\"\
 xmlns:r=\"$ns/officeDocument/2006/relationships\"><sheets>\
<sheet name=\"Summary\" sheetId=\"1\" r:id=\"rId1\"/><sheet name=\"Detail\" sheetId=\"2\" r:id=\"rId2\"/>\
</sheets><definedNames><definedName name=\"_xlnm._FilterDatabase\" localSheetId=\"1\" hidden=\"1\">\
Detail!\$A\$1:\$$last\$$r</definedName></definedNames></workbook>" \
        xl/_rels/workbook.xml.rels "$hdr<Relationships xmlns=\"$ns/package/2006/relationships\">\
<Relationship Id=\"rId1\" Type=\"$ns/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet1.xml\"/>\
<Relationship Id=\"rId2\" Type=\"$ns/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet2.xml\"/>\
<Relationship Id=\"rId3\" Type=\"$ns/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>\
</Relationships>" \
        xl/styles.xml [ss_xlStyles] \
        xl/worksheets/sheet1.xml $summary \
        xl/worksheets/sheet2.xml $detail]
}
