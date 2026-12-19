# String macros of the lsi core (names of its ROM files in the project directory). FuseSoC cannot pass a value with quotes to the
# Quartus project script (edalize writes it unescaped), so they are set here with escaped quotes.
set_global_assignment -name VERILOG_MACRO "LSI11_FILE_MICROM=\"all_22b.rom\""
