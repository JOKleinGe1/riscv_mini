# Makefile du projet riscv_mini (coeur RV32I pedagogique)
#   make          : compile l'application C, le binaire et lance la simulation
#   make sim      : idem (affiche la sortie UART + trace VCD)
#   make wave     : simulation puis ouverture de GTKWave
#   make disasm   : desassemblage de l'ELF
#   make clean    : supprime le repertoire build/

CROSS   ?= riscv32-linux-gnu-
CC      := $(CROSS)gcc
OBJCOPY := $(CROSS)objcopy
OBJDUMP := $(CROSS)objdump

IVERILOG ?= iverilog
VVP      ?= vvp
GTKWAVE  ?= gtkwave
PYTHON   ?= python3

BUILD   := build
ELF     := $(BUILD)/app.elf
BIN     := $(BUILD)/app.bin
HEX     := $(BUILD)/firmware.hex
VVP_OUT := $(BUILD)/riscv_mini.vvp
VCD     := $(BUILD)/wave.vcd
UART    := $(BUILD)/uart.out
GTKW    := wave.gtkw

RTL     := riscv_mini_core.sv
TB      := tb_riscv_mini.sv

CFLAGS  := -march=rv32i -mabi=ilp32 -O2 -g -ffreestanding \
           -nostdlib -nostartfiles -static -Wall -Wextra \
           -Wl,-T,app/linker.ld
IVFLAGS := -g2012 -s tb_riscv_mini

.PHONY: all sim wave disasm lint clean help

all: sim

$(ELF): app/crt0.S app/main.c app/linker.ld
	@mkdir -p $(BUILD)
	$(CC) $(CFLAGS) -o $@ app/crt0.S app/main.c

$(BIN): $(ELF)
	$(OBJCOPY) -O binary $< $@

# Conversion du binaire en mots de 32 bits little-endian (format $readmemh)
$(HEX): $(BIN)
	$(PYTHON) -c "import pathlib; b = pathlib.Path('$(BIN)').read_bytes(); b += bytes((-len(b)) % 4); pathlib.Path('$@').write_text(chr(10).join('%08x' % int.from_bytes(b[i:i+4], 'little') for i in range(0, len(b), 4)) + chr(10))"

$(VVP_OUT): $(RTL) $(TB)
	@mkdir -p $(BUILD)
	$(IVERILOG) $(IVFLAGS) -o $@ $(RTL) $(TB)

sim: $(VVP_OUT) $(HEX)
	$(VVP) $(VVP_OUT) +firmware=$(HEX) +words=$$(wc -l < $(HEX))

wave: sim
	$(GTKWAVE) $(VCD) $(GTKW)

disasm: $(ELF)
	$(OBJDUMP) -d -S $<

clean:
	rm -rf $(BUILD)

lint: $(RTL)
	$(IVERILOG) -g2012 -Wall -tnull $(RTL)

help:
	@printf 'Cibles : all, sim, wave, disasm, lint, clean\n'
	@printf 'RTL    : %s (coeur seul, synthétisable)\n' $(RTL)
	@printf 'TB     : %s (banc d\'essai, simulation)\n' $(TB)
	@printf 'Sorties: %s, %s, %s, %s\n' $(ELF) $(HEX) $(VCD) $(UART)
