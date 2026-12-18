# pdp11.gdbinit - octal conventions and a few helpers for debugging a PDP-11 with the GDB of gdb-port/
#
#   gdb -x gdb-port/pdp11.gdbinit program.out        or, in a session:   (gdb) source gdb-port/pdp11.gdbinit
#
# GDB prints every ADDRESS in hex whatever the radix is (x/i, disassemble, backtraces, breakpoint messages): that is how GDB works for
# all targets. This file sets the radix for the values and adds commands that dump in octal. "info registers" is octal already (pdp11-tdep.c).

set radix 8
set remotetimeout 10

define regs
  info registers
end
document regs
All registers, in octal (the same as "info registers").
end

define psw
  info registers ps
end
document psw
The processor status word: octal, the priority and the flags T N Z V C.
end

define stack
  if $argc == 0
    x/8oh $sp
  else
    x/$arg0oh $sp
  end
end
document stack
stack [N]: N words (default 8) from the stack pointer, in octal.
end

define words
  if $argc == 1
    x/8oh $arg0
  else
    x/$arg1oh $arg0
  end
end
document words
words ADDRESS [N]: N words (default 8) in octal. The address is a GDB number: 0 in front for octal, 0x for hex (01000, 0x200).
end

define bytes
  if $argc == 1
    x/16ob $arg0
  else
    x/$arg1ob $arg0
  end
end
document bytes
bytes ADDRESS [N]: N bytes (default 16) in octal.
end
