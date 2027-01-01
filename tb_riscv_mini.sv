`timescale 1ns/1ps

// =============================================================================
// tb_riscv_mini.sv
// Banc d'essai pour riscv_mini_core.
// - Charge un programme hex dans la memoire du coeur
// - Pilote l'horloge / reset
// - Affiche les caracteres emis sur l'UART MMIO et les ecrit dans build/uart.out
// - Genere un chronogramme VCD (GTKWave)
//
// Usage :
//   iverilog -g2012 -o build/sim.vvp riscv_mini_core.sv tb_riscv_mini.sv
//   vvp build/sim.vvp +firmware=build/firmware.hex +words=90
// =============================================================================

module tb_riscv_mini;

    localparam integer CLK_HALF_NS = 5;   // periode de 10 ns (100 MHz)
    localparam integer MEM_WORDS   = 16384;

    logic        clk   = 1'b0;
    logic        rst_n = 1'b0;
    logic [31:0] gpio_in = 32'h0000_000A;   // valeur lue a l'adresse MMIO GPIO_IN (0x10000008)

    wire         halted;
    wire [31:0]  exit_code;
    wire [31:0]  inst_count;
    wire [2:0]   stage;
    wire [31:0]  pc;
    wire [31:0]  instr;
    wire         reg_we;
    wire [4:0]   rd;
    wire [31:0]  reg_wdata;
    wire [31:0]  alu_result;
    wire         branch_taken;
    wire [31:0]  mem_addr;
    wire         uart_valid;
    wire [7:0]   uart_data;
    wire [31:0]  gpio_out;

    riscv_mini_core #(
        .MEM_WORDS(MEM_WORDS)
    ) dut (
        .clk           (clk),
        .rst_n         (rst_n),
        .gpio_in       (gpio_in),
        .halted        (halted),
        .exit_code     (exit_code),
        .inst_count    (inst_count),
        .stage_o       (stage),
        .pc            (pc),
        .instr         (instr),
        .reg_we_o      (reg_we),
        .rd_o          (rd),
        .reg_wdata_o   (reg_wdata),
        .alu_result_o  (alu_result),
        .branch_taken_o(branch_taken),
        .mem_addr_o    (mem_addr),
        .uart_valid    (uart_valid),
        .uart_data     (uart_data),
        .gpio_out      (gpio_out)
    );

    always #CLK_HALF_NS clk = ~clk;

    reg [1023:0] hexfile;
    integer      n;
    integer      nwords;
    integer      cycles;
    integer      uart_fd;

    initial begin
        if (!$value$plusargs("firmware=%s", hexfile))
            hexfile = "build/firmware.hex";
        if (!$value$plusargs("words=%d", nwords))
            nwords = MEM_WORDS;

        // Mise a zero puis chargement du programme
        for (n = 0; n < MEM_WORDS; n = n + 1)
            dut.mem[n] = 32'h0000_0000;
        $readmemh(hexfile, dut.mem, 0, nwords - 1);

        uart_fd = $fopen("build/uart.out", "w");
        if (uart_fd == 0) begin
            $display("[tb] Erreur : impossible d'ouvrir build/uart.out");
            $finish;
        end

        $dumpfile("build/wave.vcd");
        $dumpvars(0, tb_riscv_mini);

        cycles = 0;
        rst_n  = 1'b0;
        repeat (3) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;

        while (!halted && cycles < 200000) begin
            @(posedge clk);
            #1;
            if (uart_valid) begin
                $write("%c", uart_data);
                $fflush;
                $fwrite(uart_fd, "%c", uart_data);
            end
            cycles = cycles + 1;
        end

        $fclose(uart_fd);
        if (halted)
            $display("\n[tb] HALT apres %0d cycles (%0d instructions, %0d cycles/instr), code de retour = %0d (0x%08h)",
                     cycles, inst_count, (inst_count == 0) ? 0 : (cycles / inst_count), exit_code, exit_code);
        else
            $display("\n[tb] TIMEOUT apres %0d cycles", cycles);
        $display("[tb] GPIO_OUT = 0x%08h", gpio_out);

        $dumpflush;
        $finish;
    end

endmodule
