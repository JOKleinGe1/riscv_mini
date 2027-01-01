// Amorcage minimal pour le coeur riscv_mini (RV32I, sans libc)
//   1. Initialisation du pointeur de pile en haut de la RAM
//   2. Appel de main()
//   3. Envoi de la valeur de retour au peripherique "tohost" (arrete la simu)

.section .text.start
.global _start
_start:
    la      sp, _stack_top
    jal     ra, main           /* saut direct : main est a proximite */
    li      t0, 0x10000004     /* adresse du registre tohost */
    sw      a0, 0(t0)          /* code de retour = valeur de main */
1:
    ebreak                     /* securite : arret si tohost n'a pas gere l'ecriture */
    j       1b
