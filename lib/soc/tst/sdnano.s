/ sdnano - the SD card programs sdtest.s (reads block 0 of the card and prints it) and, with --defsym SPEED=1, sdrawspeed.s (the speed of sector reads against wb_timer) as RAM images of the
/ Tang Nano 9K targets <cpu>_psram_sd_<MHz> (docs/sdcard.md, docs/board-nano9k.md): there is no boot ROM and no tape there, wb_psram copies the image into the PSRAM after the reset.
/ The words 0 .. 027 start the program like the other images:
/   assembled as it is (build_sd_nano.sh: sdnano_vec.mem, sdspeed_vec.mem): the vm2 reads PC and PSW from the words 0 and 2, vm3, lsi, f11 and am4 start through the vector 024
/   assembled with --defsym VM1=1 (sdnano_jmp.mem, sdspeed_jmp.mem): the vm1 and t11 execute the instruction at address 0, jmp @#start
        .text
        . = 0
        .ifdef  VM1
        .word   0137, start
        .else
        .word   start, 0340
        .endif
        . = 024
        .word   start, 0340
        .ifdef  IRQ
        .include "sdirq.s"
        .else
        .ifdef  SPEED
        .include "sdrawspeed.s"
        .else
        .ifdef  LS
        .include "sdls.s"
        .else
        .ifdef  FSPEED
        .include "sdspeed.s"
        .else
        .include "sdtest.s"
        .endif
        .endif
        .endif
        .endif
