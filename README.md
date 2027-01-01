# riscv_mini — cœur RISC-V pédagogique (RV32I)

Projet d'enseignement : un **cœur RISC-V 32 bits à exécution en 5 cycles par
instruction** (*FETCH*, *DECODE*, *EXECUTE*, *MEMORY*, *WRITE-BACK*), **sans
pipeline**, écrit en **un unique fichier SystemVerilog** (`riscv_mini.sv`,
contenant le cœur et son banc d'essai), capable d'exécuter une vraie application
compilée par la chaîne croisée `riscv32-linux-gnu-gcc`.

## Structure du projet

| Fichier | Rôle |
| ------- | ---- |
| `riscv_mini_core.sv` | Cœur `riscv_mini_core` **synthétisable** (RTL seul, aucun construct de simulation) |
| `tb_riscv_mini.sv` | Banc d'essai : chargement hex, horloge/reset, UART, trace VCD |
| `app/main.c` | Application C de démonstration (sans libc) |
| `app/crt0.S` | Amorçage : initialisation de `sp`, appel de `main`, code de retour |
| `app/linker.ld` | Script de lien : tout est placé dans la RAM à partir de `0x00000000` |
| `Makefile` | Compilation C, génération du binaire, simulation `iverilog`/`vvp`, `gtkwave`, `lint` |
| `wave.gtkw` | Liste de signaux préconfigurée pour GTKWave |

## Architecture du cœur

- **RV32I**, machine à états à **5 cycles par instruction** (un cycle par
  étape), **sans pipeline** : le PC n'est mis à jour qu'à la fin de
  *WRITE-BACK*, donc une instruction termine toujours les 5 étapes avant que
  la suivante ne commence.
- **von Neumann** : instructions et données partagent une mémoire unique de
  **64 Ko** (16 384 mots de 32 bits), initialisée par `$readmemh` depuis le
  binaire compilé.
- **Banque de registres** : 32 registres `x0`–`x31`, avec `x0` figé à zéro.
- **Accès mémoire** : lecture sur deux mots consécutifs pour gérer correctement
  les octets et demi-mots non alignés (`LB`, `LBU`, `LH`, `LHU`), écriture
  octet par octet (`SB`, `SH`, `SW`).

### Les 5 étapes (FSM)

| Cycle | État | Traitement combinatoire | Actions sur `posedge clk` |
| ----- | ---- | ----------------------- | ------------------------- |
| 1 | `ST_FETCH` | Lecture de `mem[pc]` | Verrouillage de `if_id_pc` / `if_id_instr` |
| 2 | `ST_DECODE` | Décodage opcode/funct, calcul des immédiats, lecture de `regs[rs1]`/`regs[rs2]` | Verrouillage des champs `id_ex_*` |
| 3 | `ST_EXECUTE` | ALU, condition de branchement, cible `JAL`/`JALR` | Verrouillage des champs `ex_mem_*` |
| 4 | `ST_MEMORY` | Lecture mémoire (`LB/LH/LW/LBU/LHU`) ou MMIO, calcul des masques d'écriture | Écriture mémoire octet par octet, UART / `tohost`, verrouillage `mem_wb_*` |
| 5 | `ST_WB` | Choix de la donnée à écrire (`ALU`, `mem`, `pc+4`) | Écriture dans `regs[rd]`, mise à jour du `pc`, fin d'instruction |

Les registres d'étape (`if_id_*`, `id_ex_*`, `ex_mem_*`, `mem_wb_*`) ne sont
pas chevauchés : ils servent uniquement à conserver les valeurs d'un cycle au
suivant et rendent visible la frontière entre les étapes dans GTKWave. Le
signal `stage` du banc d'essai affiche l'état courant du FSM.

### Instructions implémentées

| Groupe | Instructions |
| ------ | ------------ |
| U / J | `LUI`, `AUIPC`, `JAL`, `JALR` |
| Branchements | `BEQ`, `BNE`, `BLT`, `BGE`, `BLTU`, `BGEU` |
| Chargements | `LB`, `LH`, `LW`, `LBU`, `LHU` |
| Sauvegardes | `SB`, `SH`, `SW` |
| Opérations immédiates | `ADDI`, `SLTI`, `SLTIU`, `XORI`, `ORI`, `ANDI`, `SLLI`, `SRLI`, `SRAI` |
| Opérations registre | `ADD`, `SUB`, `SLL`, `SLT`, `SLTU`, `XOR`, `SRL`, `SRA`, `OR`, `AND` |
| Divers | `FENCE` (NOP), `ECALL` / `EBREAK` (arrêt), instruction inconnue (arrêt) |

### Périphériques mémoire-mappés (MMIO)

| Adresse | Accès | Effet |
| ------- | ----- | ----- |
| `0x10000000` | écriture (`SW`) | **UART** : l'octet de poids faible est affiché sur la sortie de simulation et écrit dans `build/uart.out` |
| `0x10000004` | écriture (`SW`) | **tohost** : arrêt de la simulation, la valeur est le code de retour |
| `0x10000008` | lecture (`LW`) | **GPIO_IN** : entrée GPIO 32 bits (valeur fournie par le banc d'essai, `gpio_in = 10` par défaut) |
| `0x1000000C` | lecture/écriture (`LW`/`SW`) | **GPIO_OUT** : registre de sortie GPIO 32 bits (mémoire-mappé, relisible) |

## Utilisation

```sh
make            # compile l'application, génère firmware.hex et lance la simulation
make sim        # équivalent à make
make wave       # simulation puis ouverture de GTKWave (build/wave.vcd + wave.gtkw)
make disasm     # désassemble build/app.elf
make clean      # supprime build/
```

Sortie attendue de `make sim` :

```text
Bonjour depuis le coeur RISC-V !
Somme de 1 a n = 0x00000037

[tb] HALT apres 1590 cycles (318 instructions, 5 cycles/instr), code de retour = 55 (0x00000037)
[tb] GPIO_OUT = 0x00000037
```

Le banc d'essai produit aussi :

- `build/uart.out` : les caractères émis sur l'UART ;
- `build/wave.vcd` : le chronogramme (à ouvrir avec `make wave`) ;
- `build/app.elf`, `build/app.bin`, `build/firmware.hex` : l'application et sa
  image mémoire chargée par `$readmemh`.

## Chaîne de compilation

L'application est compilée en RV32I « bare-metal » sans libc :

```sh
riscv32-linux-gnu-gcc -march=rv32i -mabi=ilp32 -O2 -g \
    -ffreestanding -nostdlib -nostartfiles -static \
    -Wl,-T,app/linker.ld -o build/app.elf app/crt0.S app/main.c
riscv32-linux-gnu-objcopy -O binary build/app.elf build/app.bin
```

Un script Python inclus dans le `Makefile` convertit `app.bin` en mots de
32 bits little-endian (`firmware.hex`) au format attendu par `$readmemh`.
Le banc d'essai reçoit le nombre de mots via `+words=...` pour éviter tout
avertissement de lecture hors fichier.

## Modifier l'application

Éditez `app/main.c` puis relancez `make` : les dépendances du `Makefile`
recompilent automatiquement l'ELF, le binaire, `firmware.hex` et la simulation.
Pour changer la borne `n` de la somme, modifiez `gpio_in` dans le banc d'essai
(`tb_riscv_mini`).
Le programme écrit aussi le résultat dans le registre GPIO de sortie (`0x1000000C`),
affiché en fin de simulation.

## Synthèse

Le cœur (`riscv_mini_core.sv`) est écrit en SystemVerilog synthétisable :
- pas de `$display`/`$readmemh`/`$dump*`/`#delay` dans le RTL (seulement un
  `initial` d'initialisation mémoire conditionné par `INIT_FILE`, compatible
  avec l'inférence de BRAM) ;
- logique purement synchrone sur `posedge clk` avec reset asynchrone actif bas ;
- types explicites (`typedef enum` pour l'état FSM et la source de write-back),
  `unique case`, largeur d'adresse dérivée de `MEM_WORDS` (`$clog2`) ;
- la mémoire `mem` (tableau de mots 32 bits) est inférée comme RAM synchrone.

Vérification rapide (lint iverilog, sans simulation) :

```sh
make lint
```

> Remarque : les constructions `unique case` déclenchent des avertissements
> "sorry" d'iverilog (qualité ignorée par son backend de simulation) mais sont
> acceptées par les outils de synthèse.

## Limites pédagogiques

- Pas de pipeline (une instruction occupe les 5 cycles du début à la fin),
  ni cache, ni prédiction de branchement : volontairement simple pour rendre
  chaque étape lisible dans GTKWave.
- Pas de CSR, d'interruptions ni d'exceptions (les `ECALL`/`EBREAK` arrêtent
  simplement le cœur).
- `LW` suppose une adresse alignée sur 4 octets ; `LB`/`LH` et `SB`/`SH`
  gèrent les désalignements.
- Pas de libc : l'affichage passe uniquement par le périphérique UART MMIO.
