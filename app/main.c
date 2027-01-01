/* Application C minimale pour le coeur riscv_mini.
 * Aucune libc : les caracteres sont ecrits directement dans le peripheral UART
 * memoire-mappe a l'adresse 0x10000000.
 *
 * Peripheriques MMIO :
 *   0x10000000 : UART (ecriture, 1 octet)
 *   0x10000004 : tohost (ecriture, arret)
 *   0x10000008 : GPIO_IN  (lecture, 32 bits)
 *   0x1000000C : GPIO_OUT (ecriture, 32 bits)
 */

#include <stdint.h>

#define UART_ADDR     ((volatile uint32_t *)0x10000000u)
#define TOHOST_ADDR   ((volatile uint32_t *)0x10000004u)
#define GPIO_IN_ADDR  (*(volatile uint32_t *)0x10000008u)
#define GPIO_OUT_ADDR ((volatile uint32_t *)0x1000000Cu)

static void putc(char c)
{
    *UART_ADDR = (uint32_t)(unsigned char)c;
}

static void puts_uart(const char *s)
{
    while (*s != '\0') {
        putc(*s);
        s++;
    }
}

static void print_hex32(uint32_t v)
{
    static const char digits[] = "0123456789abcdef";
    int shift;

    putc('0');
    putc('x');
    for (shift = 28; shift >= 0; shift -= 4)
        putc(digits[(v >> shift) & 0xFu]);
}

int main(void)
{
    uint32_t n = GPIO_IN_ADDR;   // valeur fournie par le banc d'essai (10)
    uint32_t sum = 0;
    uint32_t i;

    for (i = 1; i <= n; i++)
        sum += i;

    /* Ecrit le resultat sur le GPIO de sortie (registre memoire-mappe) */
    *GPIO_OUT_ADDR = sum;

    puts_uart("Bonjour depuis le coeur RISC-V !\n");
    puts_uart("Somme de 1 a n = ");
    print_hex32(sum);
    puts_uart("\n");

    return (int)sum;
}
