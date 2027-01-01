// =============================================================================
// riscv_mini_core.sv
// Coeur RISC-V RV32I minimal, pedagogique et SYNTHETISABLE (SystemVerilog).
//
// Execution en 5 cycles par instruction, SANS PIPELINE :
//   1. FETCH     : lecture de l'instruction en memoire
//   2. DECODE    : decodage, immediats, lecture des registres
//   3. EXECUTE   : ALU / condition de branchement / adresse memoire
//   4. MEMORY    : lecture/ecriture memoire ou peripherique MMIO
//   5. WRITE-BACK: ecriture du resultat dans le registre destination, MAJ du PC
//
// Une instruction termine les 5 etapes avant que la suivante ne commence.
// Les registres d'etage (if_id / id_ex / ex_mem / mem_wb) materialisent la
// frontiere entre etapes (utiles pour l'observation en simulation/GTKWave).
//
// Architecture : von Neumann, memoire unique (instructions + donnees), 64 Ko
// par defaut. La memoire est inferee comme RAM synchrone (lecture/ecriture).
//
// Sous-ensemble RV32I :
//   LUI, AUIPC, JAL, JALR, BEQ/BNE/BLT/BGE/BLTU/BGEU,
//   LB/LH/LW/LBU/LHU, SB/SH/SW,
//   ADDI/SLTI/SLTIU/XORI/ORI/ANDI/SLLI/SRLI/SRAI,
//   ADD/SUB/SLL/SLT/SLTU/XOR/SRL/SRA/OR/AND,
//   FENCE (NOP), ECALL/EBREAK (arret).
//
// MMIO :
//   0x1000_0000 (ecriture) : UART     -- octet de poids faible sur uart_data
//   0x1000_0004 (ecriture) : tohost   -- arret, exit_code = valeur ecrite
//   0x1000_0008 (lecture)  : GPIO_IN  -- renvoie gpio_in (entree GPIO)
//   0x1000_000C (ecriture) : GPIO_OUT -- registre de sortie GPIO (32 bits)
// =============================================================================

module riscv_mini_core #(
    parameter int unsigned MEM_WORDS    = 16384,              // 16384 mots = 64 Ko
    parameter logic [31:0] RESET_PC     = 32'h0000_0000,
    parameter logic [31:0] UART_ADDR    = 32'h1000_0000,
    parameter logic [31:0] TOHOST_ADDR  = 32'h1000_0004,
    parameter logic [31:0] GPIO_IN_ADDR = 32'h1000_0008,
    parameter logic [31:0] GPIO_OUT_ADDR= 32'h1000_000C,
    parameter              INIT_FILE    = ""                  // optionnel (simulation)
)(
    input  logic        clk,
    input  logic        rst_n,
    input  logic [31:0] gpio_in,

    output logic        halted,
    output logic [31:0] exit_code,
    output logic [31:0] inst_count,

    // Signaux observes dans le chronogramme GTKWave
    output logic [2:0]  stage_o,
    output logic [31:0] pc,
    output logic [31:0] instr,
    output logic        reg_we_o,
    output logic [4:0]  rd_o,
    output logic [31:0] reg_wdata_o,
    output logic [31:0] alu_result_o,
    output logic        branch_taken_o,
    output logic [31:0] mem_addr_o,

    // Sortie UART (valide pendant 1 cycle)
    output logic        uart_valid,
    output logic [7:0]  uart_data,

    // GPIO
    output logic [31:0] gpio_out
);

    localparam logic [31:0] MEM_BYTES = MEM_WORDS * 4;
    localparam int unsigned ADDR_W    = $clog2(MEM_WORDS);

    // Etats de la machine a etats (1 cycle chacun = 5 cycles/instruction)
    typedef enum logic [2:0] {
        ST_FETCH   = 3'd0,
        ST_DECODE  = 3'd1,
        ST_EXECUTE = 3'd2,
        ST_MEMORY  = 3'd3,
        ST_WB      = 3'd4
    } state_t;

    // Source du write-back
    typedef enum logic [1:0] {
        WB_ALU  = 2'd0,
        WB_MEM  = 2'd1,
        WB_PC4  = 2'd2,
        WB_NONE = 2'd3
    } wb_src_t;

    state_t      state;
    logic [31:0] mem  [0:MEM_WORDS-1];   // memoire unique (instr + donnees)
    logic [31:0] regs [0:31];            // banque de registres (x0 = 0)

    // Initialisation optionnelle de la memoire (BRAM init en synthese,
    // chargement du programme en simulation). Ignore si INIT_FILE est vide.
    initial begin
        if (INIT_FILE != "")
            $readmemh(INIT_FILE, mem);
    end

    // Registres d'etage : aucun chevauchement d'instructions, ils servent
    // uniquement a conserver les valeurs entre deux cycles consecutifs.
    // --- IF/ID ---
    logic [31:0] if_id_pc;
    logic [31:0] if_id_instr;

    // --- ID/EX ---
    logic [31:0] id_ex_pc;
    logic [31:0] id_ex_rs1_val, id_ex_rs2_val;
    logic [31:0] id_ex_imm_i, id_ex_imm_s, id_ex_imm_b, id_ex_imm_u, id_ex_imm_j;
    logic [4:0]  id_ex_rd;
    logic [3:0]  id_ex_funct3;
    logic [6:0]  id_ex_funct7;
    logic        id_ex_instr30;
    wb_src_t     id_ex_wb_src;
    logic        id_ex_reg_we;
    logic        id_ex_lui, id_ex_auipc, id_ex_jal, id_ex_jalr;
    logic        id_ex_branch, id_ex_load, id_ex_store;
    logic        id_ex_opimm, id_ex_op;
    logic        id_ex_halt;

    // --- EX/MEM ---
    logic [31:0] ex_mem_pc4;
    logic [31:0] ex_mem_alu;
    logic [31:0] ex_mem_rs2_val;
    logic [31:0] ex_mem_addr;
    logic [31:0] ex_mem_next_pc;
    logic [4:0]  ex_mem_rd;
    logic [3:0]  ex_mem_funct3;
    wb_src_t     ex_mem_wb_src;
    logic        ex_mem_reg_we;
    logic        ex_mem_branch_taken;
    logic        ex_mem_jump;
    logic        ex_mem_load;
    logic        ex_mem_store;
    logic        ex_mem_halt;

    // --- MEM/WB ---
    logic [31:0] mem_wb_pc4;
    logic [31:0] mem_wb_alu;
    logic [31:0] mem_wb_load_data;
    logic [31:0] mem_wb_next_pc;
    logic [4:0]  mem_wb_rd;
    wb_src_t     mem_wb_wb_src;
    logic        mem_wb_reg_we;
    logic        mem_wb_halt;

    // =========================================================================
    // 1. FETCH : lecture de l'instruction a l'adresse pc
    // =========================================================================
    wire [31:0] fetch_instr = (pc < MEM_BYTES) ? mem[pc[ADDR_W+1:2]] : 32'h0000_0000;

    // =========================================================================
    // 2. DECODE : champs, immediats, lecture des registres et controle
    // =========================================================================
    wire [6:0] dec_opcode = if_id_instr[6:0];
    wire [4:0] dec_rd     = if_id_instr[11:7];
    wire [3:0] dec_funct3 = if_id_instr[14:12];
    wire [4:0] dec_rs1    = if_id_instr[19:15];
    wire [4:0] dec_rs2    = if_id_instr[24:20];
    wire [6:0] dec_funct7 = if_id_instr[31:25];

    wire [31:0] dec_rs1_val = (dec_rs1 == 5'd0) ? 32'd0 : regs[dec_rs1];
    wire [31:0] dec_rs2_val = (dec_rs2 == 5'd0) ? 32'd0 : regs[dec_rs2];

    wire [31:0] dec_imm_i = {{20{if_id_instr[31]}}, if_id_instr[31:20]};
    wire [31:0] dec_imm_s = {{20{if_id_instr[31]}}, if_id_instr[31:25], if_id_instr[11:7]};
    wire [31:0] dec_imm_b = {{19{if_id_instr[31]}}, if_id_instr[31], if_id_instr[7],
                             if_id_instr[30:25], if_id_instr[11:8], 1'b0};
    wire [31:0] dec_imm_u = {if_id_instr[31:12], 12'b0};
    wire [31:0] dec_imm_j = {{11{if_id_instr[31]}}, if_id_instr[31], if_id_instr[19:12],
                             if_id_instr[20], if_id_instr[30:21], 1'b0};

    wire dec_lui    = (dec_opcode == 7'b0110111);
    wire dec_auipc  = (dec_opcode == 7'b0010111);
    wire dec_jal    = (dec_opcode == 7'b1101111);
    wire dec_jalr   = (dec_opcode == 7'b1100111);
    wire dec_branch = (dec_opcode == 7'b1100011);
    wire dec_load   = (dec_opcode == 7'b0000011);
    wire dec_store  = (dec_opcode == 7'b0100011);
    wire dec_opimm  = (dec_opcode == 7'b0010011);
    wire dec_op     = (dec_opcode == 7'b0110011);
    wire dec_fence  = (dec_opcode == 7'b0001111);
    wire dec_system = (dec_opcode == 7'b1110011);

    wire dec_ebreak = (if_id_instr == 32'h0010_0073);
    wire dec_ecall  = (if_id_instr == 32'h0000_0073);
    wire dec_valid  = dec_lui || dec_auipc || dec_jal || dec_jalr ||
                      dec_branch || dec_load || dec_store || dec_opimm ||
                      dec_op || dec_fence || dec_ecall || dec_ebreak;
    wire dec_halt   = dec_ecall || dec_ebreak || !dec_valid;

    wire [1:0] dec_wb_src = (dec_lui || dec_auipc || dec_opimm || dec_op) ? WB_ALU :
                            (dec_jal || dec_jalr) ? WB_PC4 :
                            dec_load              ? WB_MEM : WB_NONE;
    wire dec_reg_we = (dec_rd != 5'd0) && (dec_wb_src != WB_NONE);

    // =========================================================================
    // 3. EXECUTE : ALU, condition de branchement et cible de saut
    // =========================================================================
    logic [31:0] exe_alu;
    always @(*) begin
        if (id_ex_opimm) begin
            case (id_ex_funct3)
                3'b000: exe_alu = id_ex_rs1_val + id_ex_imm_i;                  // ADDI
                3'b010: exe_alu = ($signed(id_ex_rs1_val) < $signed(id_ex_imm_i)) ? 32'd1 : 32'd0; // SLTI
                3'b011: exe_alu = (id_ex_rs1_val < id_ex_imm_i) ? 32'd1 : 32'd0; // SLTIU
                3'b100: exe_alu = id_ex_rs1_val ^ id_ex_imm_i;                  // XORI
                3'b110: exe_alu = id_ex_rs1_val | id_ex_imm_i;                  // ORI
                3'b111: exe_alu = id_ex_rs1_val & id_ex_imm_i;                  // ANDI
                3'b001: exe_alu = id_ex_rs1_val << id_ex_imm_i[4:0];            // SLLI
                3'b101: exe_alu = id_ex_instr30 ? ($signed(id_ex_rs1_val) >>> id_ex_imm_i[4:0])
                                                : (id_ex_rs1_val >> id_ex_imm_i[4:0]); // SRAI / SRLI
                default: exe_alu = 32'd0;
            endcase
        end else if (id_ex_op) begin
            case ({id_ex_funct7, id_ex_funct3})
                {7'b0000000, 3'b000}: exe_alu = id_ex_rs1_val + id_ex_rs2_val;    // ADD
                {7'b0100000, 3'b000}: exe_alu = id_ex_rs1_val - id_ex_rs2_val;    // SUB
                {7'b0000000, 3'b001}: exe_alu = id_ex_rs1_val << id_ex_rs2_val[4:0]; // SLL
                {7'b0000000, 3'b010}: exe_alu = ($signed(id_ex_rs1_val) < $signed(id_ex_rs2_val)) ? 32'd1 : 32'd0; // SLT
                {7'b0000000, 3'b011}: exe_alu = (id_ex_rs1_val < id_ex_rs2_val) ? 32'd1 : 32'd0; // SLTU
                {7'b0000000, 3'b100}: exe_alu = id_ex_rs1_val ^ id_ex_rs2_val;    // XOR
                {7'b0000000, 3'b101}: exe_alu = id_ex_rs1_val >> id_ex_rs2_val[4:0]; // SRL
                {7'b0100000, 3'b101}: exe_alu = $signed(id_ex_rs1_val) >>> id_ex_rs2_val[4:0];   // SRA
                {7'b0000000, 3'b110}: exe_alu = id_ex_rs1_val | id_ex_rs2_val;    // OR
                {7'b0000000, 3'b111}: exe_alu = id_ex_rs1_val & id_ex_rs2_val;    // AND
                default: exe_alu = 32'd0;
            endcase
        end else if (id_ex_lui) begin
            exe_alu = id_ex_imm_u;
        end else if (id_ex_auipc) begin
            exe_alu = id_ex_pc + id_ex_imm_u;
        end else begin
            exe_alu = 32'd0;
        end
    end

    logic exe_branch_taken;
    always @(*) begin
        case (id_ex_funct3)
            3'b000: exe_branch_taken = (id_ex_rs1_val == id_ex_rs2_val);         // BEQ
            3'b001: exe_branch_taken = (id_ex_rs1_val != id_ex_rs2_val);         // BNE
            3'b100: exe_branch_taken = ($signed(id_ex_rs1_val) <  $signed(id_ex_rs2_val)); // BLT
            3'b101: exe_branch_taken = ($signed(id_ex_rs1_val) >= $signed(id_ex_rs2_val)); // BGE
            3'b110: exe_branch_taken = (id_ex_rs1_val <  id_ex_rs2_val);         // BLTU
            3'b111: exe_branch_taken = (id_ex_rs1_val >= id_ex_rs2_val);         // BGEU
            default: exe_branch_taken = 1'b0;
        endcase
    end

    wire exe_jump = id_ex_jal || id_ex_jalr;
    wire [31:0] exe_target = id_ex_jal  ? (id_ex_pc + id_ex_imm_j) :
                             id_ex_jalr ? ((id_ex_rs1_val + id_ex_imm_i) & ~32'd1) :
                                          (id_ex_pc + id_ex_imm_b);
    wire [31:0] exe_next_pc = (exe_jump || (id_ex_branch && exe_branch_taken))
                              ? exe_target : (id_ex_pc + 32'd4);
    wire [31:0] exe_mem_addr = id_ex_rs1_val + (id_ex_store ? id_ex_imm_s : id_ex_imm_i);

    // =========================================================================
    // 4. MEMORY : lecture / ecriture en memoire et peripheriques MMIO
    // =========================================================================
    wire [ADDR_W-1:0] mem_word_idx = ex_mem_addr[ADDR_W+1:2];
    wire [ADDR_W-1:0] mem_word_idx_next = mem_word_idx + {{(ADDR_W-1){1'b0}}, 1'b1};
    wire [31:0] mem_hi_word  = mem[mem_word_idx_next]; // RAM 64 Ko : index sur ADDR_W bits
    wire [63:0] mem_rd_pair  = {mem_hi_word, mem[mem_word_idx]};
    wire [31:0] mem_rd_shift = mem_rd_pair >> {ex_mem_addr[1:0], 3'b000};

    logic [31:0] mem_load_data;
    always @(*) begin
        mem_load_data = mem_rd_shift;
        unique case (ex_mem_funct3)
            3'b000: mem_load_data = {{24{mem_rd_shift[7]}},  mem_rd_shift[7:0]};   // LB
            3'b001: mem_load_data = {{16{mem_rd_shift[15]}}, mem_rd_shift[15:0]};  // LH
            3'b010: mem_load_data = mem_rd_shift[31:0];                             // LW
            3'b100: mem_load_data = {24'd0, mem_rd_shift[7:0]};                     // LBU
            3'b101: mem_load_data = {16'd0, mem_rd_shift[15:0]};                    // LHU
            default: mem_load_data = 32'd0;
        endcase
        if (ex_mem_addr == GPIO_IN_ADDR)
            mem_load_data = gpio_in;
        else if (ex_mem_addr == GPIO_OUT_ADDR)
            mem_load_data = gpio_out;
    end

    wire [2:0] mem_st_size  = (ex_mem_funct3[1:0] == 2'b00) ? 3'd1 :        // SB
                              (ex_mem_funct3[1:0] == 2'b01) ? 3'd2 : 3'd4;  // SH / SW
    wire [63:0] mem_st_shift = {32'd0, ex_mem_rs2_val} << {ex_mem_addr[1:0], 3'b000};
    wire [3:0]  mem_st_end   = {1'b0, ex_mem_addr[1:0]} + mem_st_size;
    wire        mem_addr_is_mmio = (ex_mem_addr == UART_ADDR) ||
                                   (ex_mem_addr == TOHOST_ADDR) ||
                                   (ex_mem_addr == GPIO_IN_ADDR) ||
                                   (ex_mem_addr == GPIO_OUT_ADDR);

    // =========================================================================
    // 5. WRITE-BACK : selection de la donnee et ecriture dans le registre
    // =========================================================================
    wire [31:0] wb_result = (mem_wb_wb_src == WB_MEM) ? mem_wb_load_data :
                            (mem_wb_wb_src == WB_PC4) ? mem_wb_pc4 :
                            mem_wb_alu;

    // Signaux exposes pour GTKWave
    assign stage_o        = state;
    assign instr          = (state == ST_FETCH) ? fetch_instr : if_id_instr;
    assign reg_we_o       = (state == ST_WB) && mem_wb_reg_we && (mem_wb_rd != 5'd0);
    assign rd_o           = (state == ST_WB) ? mem_wb_rd : dec_rd;
    assign reg_wdata_o    = wb_result;
    assign alu_result_o   = (state == ST_EXECUTE) ? exe_alu : ex_mem_alu;
    assign branch_taken_o = (state == ST_EXECUTE) && id_ex_branch && exe_branch_taken;
    assign mem_addr_o     = (state == ST_MEMORY) ? ex_mem_addr :
                            (state == ST_EXECUTE) ? exe_mem_addr : 32'd0;

    // =========================================================================
    // Sequentiel : FSM a 5 etats, aucun chevauchement d'instructions
    // =========================================================================
    integer r;
    integer k;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pc          <= RESET_PC;
            state       <= ST_FETCH;
            halted      <= 1'b0;
            exit_code   <= 32'd0;
            inst_count  <= 32'd0;
            uart_valid  <= 1'b0;
            uart_data   <= 8'd0;
            for (r = 0; r < 32; r = r + 1)
                regs[r] <= 32'd0;

            if_id_pc      <= 32'd0;
            if_id_instr   <= 32'd0;
            id_ex_pc      <= 32'd0;
            id_ex_rs1_val <= 32'd0;
            id_ex_rs2_val <= 32'd0;
            id_ex_imm_i   <= 32'd0;
            id_ex_imm_s   <= 32'd0;
            id_ex_imm_b   <= 32'd0;
            id_ex_imm_u   <= 32'd0;
            id_ex_imm_j   <= 32'd0;
            id_ex_rd      <= 5'd0;
            id_ex_funct3  <= 4'd0;
            id_ex_funct7  <= 7'd0;
            id_ex_instr30 <= 1'b0;
            id_ex_wb_src  <= WB_NONE;
            id_ex_reg_we  <= 1'b0;
            id_ex_lui     <= 1'b0;
            id_ex_auipc   <= 1'b0;
            id_ex_jal     <= 1'b0;
            id_ex_jalr    <= 1'b0;
            id_ex_branch  <= 1'b0;
            id_ex_load    <= 1'b0;
            id_ex_store   <= 1'b0;
            id_ex_opimm   <= 1'b0;
            id_ex_op      <= 1'b0;
            id_ex_halt    <= 1'b0;

            ex_mem_pc4          <= 32'd0;
            ex_mem_alu          <= 32'd0;
            ex_mem_rs2_val      <= 32'd0;
            ex_mem_addr         <= 32'd0;
            ex_mem_next_pc      <= 32'd0;
            ex_mem_rd           <= 5'd0;
            ex_mem_funct3       <= 4'd0;
            ex_mem_wb_src       <= WB_NONE;
            ex_mem_reg_we       <= 1'b0;
            ex_mem_branch_taken <= 1'b0;
            ex_mem_jump         <= 1'b0;
            ex_mem_load         <= 1'b0;
            ex_mem_store        <= 1'b0;
            ex_mem_halt         <= 1'b0;

            mem_wb_pc4       <= 32'd0;
            mem_wb_alu       <= 32'd0;
            mem_wb_load_data <= 32'd0;
            mem_wb_next_pc   <= 32'd0;
            mem_wb_rd        <= 5'd0;
            mem_wb_wb_src    <= WB_NONE;
            mem_wb_reg_we    <= 1'b0;
            mem_wb_halt      <= 1'b0;
            gpio_out         <= 32'd0;
        end else if (!halted) begin
            uart_valid <= 1'b0;

            unique case (state)
                // --- Cycle 1 : FETCH -----------------------------------------
                ST_FETCH: begin
                    if_id_pc    <= pc;
                    if_id_instr <= fetch_instr;
                    state       <= ST_DECODE;
                end

                // --- Cycle 2 : DECODE ----------------------------------------
                ST_DECODE: begin
                    id_ex_pc       <= if_id_pc;
                    id_ex_rs1_val  <= dec_rs1_val;
                    id_ex_rs2_val  <= dec_rs2_val;
                    id_ex_imm_i    <= dec_imm_i;
                    id_ex_imm_s    <= dec_imm_s;
                    id_ex_imm_b    <= dec_imm_b;
                    id_ex_imm_u    <= dec_imm_u;
                    id_ex_imm_j    <= dec_imm_j;
                    id_ex_rd       <= dec_rd;
                    id_ex_funct3   <= dec_funct3;
                    id_ex_funct7   <= dec_funct7;
                    id_ex_instr30  <= if_id_instr[30];
                    id_ex_wb_src   <= dec_wb_src;
                    id_ex_reg_we   <= dec_reg_we;
                    id_ex_lui      <= dec_lui;
                    id_ex_auipc    <= dec_auipc;
                    id_ex_jal      <= dec_jal;
                    id_ex_jalr     <= dec_jalr;
                    id_ex_branch   <= dec_branch;
                    id_ex_load     <= dec_load;
                    id_ex_store    <= dec_store;
                    id_ex_opimm    <= dec_opimm;
                    id_ex_op       <= dec_op;
                    id_ex_halt     <= dec_halt;
                    state          <= ST_EXECUTE;
                end

                // --- Cycle 3 : EXECUTE ---------------------------------------
                ST_EXECUTE: begin
                    ex_mem_pc4          <= id_ex_pc + 32'd4;
                    ex_mem_alu          <= exe_alu;
                    ex_mem_rs2_val      <= id_ex_rs2_val;
                    ex_mem_addr         <= exe_mem_addr;
                    ex_mem_next_pc      <= exe_next_pc;
                    ex_mem_rd           <= id_ex_rd;
                    ex_mem_funct3       <= id_ex_funct3;
                    ex_mem_wb_src       <= id_ex_wb_src;
                    ex_mem_reg_we       <= id_ex_reg_we;
                    ex_mem_branch_taken <= id_ex_branch && exe_branch_taken;
                    ex_mem_jump         <= exe_jump;
                    ex_mem_load         <= id_ex_load;
                    ex_mem_store        <= id_ex_store;
                    ex_mem_halt         <= id_ex_halt;
                    state               <= ST_MEMORY;
                end

                // --- Cycle 4 : MEMORY ----------------------------------------
                ST_MEMORY: begin
                    // Ecriture octet par octet (SB, SH, SW, meme non alignes)
                    if (ex_mem_store && !mem_addr_is_mmio) begin
                        for (k = 0; k < 8; k = k + 1) begin
                            if (k >= int'({1'b0, ex_mem_addr[1:0]}) && k < int'(mem_st_end)) begin
                                if (k < 4)
                                    mem[mem_word_idx][8*k +: 8] <= mem_st_shift[8*k +: 8];
                                else
                                    mem[mem_word_idx_next][8*(k-4) +: 8] <= mem_st_shift[8*k +: 8];
                            end
                        end
                    end

                    // Peripherique UART
                    if (ex_mem_store && (ex_mem_addr == UART_ADDR)) begin
                        uart_valid <= 1'b1;
                        uart_data  <= ex_mem_rs2_val[7:0];
                    end

                    // Peripherique GPIO OUT (registre de sortie memoire-mappe)
                    if (ex_mem_store && (ex_mem_addr == GPIO_OUT_ADDR)) begin
                        gpio_out <= ex_mem_rs2_val;
                    end

                    // Peripherique tohost : code de retour + demande d'arret
                    if (ex_mem_store && (ex_mem_addr == TOHOST_ADDR)) begin
                        exit_code   <= ex_mem_rs2_val;
                        mem_wb_halt <= 1'b1;
                    end else begin
                        mem_wb_halt <= ex_mem_halt;
                    end

                    mem_wb_pc4       <= ex_mem_pc4;
                    mem_wb_alu       <= ex_mem_alu;
                    mem_wb_load_data <= mem_load_data;
                    mem_wb_next_pc   <= ex_mem_next_pc;
                    mem_wb_rd        <= ex_mem_rd;
                    mem_wb_wb_src    <= ex_mem_wb_src;
                    mem_wb_reg_we    <= ex_mem_reg_we;
                    state            <= ST_WB;
                end

                // --- Cycle 5 : WRITE-BACK ------------------------------------
                ST_WB: begin
                    inst_count <= inst_count + 32'd1;
                    if (mem_wb_reg_we && (mem_wb_rd != 5'd0))
                        regs[mem_wb_rd] <= wb_result;
                    if (mem_wb_halt)
                        halted <= 1'b1;
                    else
                        pc <= mem_wb_next_pc;
                    state <= ST_FETCH;
                end

                default: state <= ST_FETCH;
            endcase
        end
    end

endmodule
