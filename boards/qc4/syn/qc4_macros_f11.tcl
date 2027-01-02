# String macros of the f11 core (names of its ROM files in the project directory). FuseSoC cannot pass a value with quotes to the
# Quartus project script (edalize writes it unescaped), so they are set here with escaped quotes.
set_global_assignment -name VERILOG_MACRO "F11_FILE_MICROM_000=\"000.rom\""
set_global_assignment -name VERILOG_MACRO "F11_FILE_MICROM_001=\"001.rom\""
set_global_assignment -name VERILOG_MACRO "F11_FILE_MICROM_002=\"002.rom\""
