# Reads a BOM CSV (UTF-8, header RefDes,PartNumber,Description) into {ref pn desc} rows.
package require csv
proc readBom {path} {
    set f [open $path r]
    fconfigure $f -encoding utf-8
    set lines [split [string trimright [read $f] \n] \n]
    close $f
    set rows {}
    foreach line [lrange $lines 1 end] {
        set line [string trimright $line \r]
        if {$line eq ""} { continue }
        lappend rows [lrange [csv::split $line] 0 2]
    }
    return $rows
}
