# bomreport -- summarizes a BOM CSV into report.json and zips the output folder.
#
#   tclsh main.tcl <bom.csv> <output folder>
#
# Writes <output folder>/report.json (parts per part number, refdes normalized)
# and <output folder>/report.zip.

source lib/helpers.tcl
lappend auto_path [file join [file dirname [info script]] vendor]
package require json::write
package require bomutil 1.2

if {[llength $argv] != 2} {
    puts stderr "usage: tclsh main.tcl <bom.csv> <output folder>"
    exit 1
}
lassign $argv csvFile outDir
file mkdir $outDir

set rows [readBom $csvFile]
set groups [dict create]
foreach row $rows {
    lassign $row ref pn desc
    dict lappend groups $pn [bomutil::normRef $ref]
}
set parts {}
dict for {pn refs} $groups {
    lappend parts [json::write object \
        partNumber [json::write string $pn] \
        qty [llength $refs] \
        refdes [json::write array {*}[lmap r [lsort -dictionary $refs] {json::write string $r}]]]
}
set f [open [file join $outDir report.json] w]
fconfigure $f -encoding utf-8
puts $f [json::write object source [json::write string [file tail $csvFile]] \
    rows [llength $rows] parts [json::write array {*}$parts]]
close $f

exec powershell -NoProfile -ExecutionPolicy Bypass \
    -File [file join [file dirname [info script]] scripts zip_output.ps1] [file nativename $outDir]
puts "done: [file nativename [file join $outDir report.json]]"
