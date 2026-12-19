# Makes test128.mem (one 128-bit hex line per cache line of the DDR3 bridge) from test.mem (srecord style: "@word-address" records
# followed by 16-bit hex words). Run by the project script of FuseSoC in the work directory, where test.mem is.
# A word of the image is bits [16*w +: 16] of line (address / 8), w = address mod 8; words that are not in the image are zero.
set fin [open test.mem r]
set a 0
set maxa -1
while {[gets $fin line] >= 0} {
    set line [string trim $line]
    if {$line eq "" || [string match "/*" $line] || [string match "//*" $line]} continue
    foreach tok [split $line] {
        if {$tok eq ""} continue
        if {[string index $tok 0] eq "@"} {
            scan [string range $tok 1 end] %x a
        } else {
            scan $tok %x w($a)
            if {$a > $maxa} { set maxa $a }
            incr a
        }
    }
}
close $fin
set nlines [expr {($maxa + 8) / 8}]
set fout [open test128.mem w]
for {set i 0} {$i < $nlines} {incr i} {
    set s ""
    for {set k 7} {$k >= 0} {incr k -1} {
        set idx [expr {$i * 8 + $k}]
        append s [format %04X [expr {[info exists w($idx)] ? $w($idx) : 0}]]
    }
    puts $fout $s
}
close $fout
puts "test128.mem: $nlines lines of 128 bits from [expr {$maxa + 1}] words"
