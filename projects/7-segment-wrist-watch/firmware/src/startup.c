// Vector table, reset handler and the two C library functions the compiler may call.
// The firmware links without a C library.

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Defined by stm32l072cz.ld.
extern uint32_t _estack;
extern uint32_t _sidata;
extern uint32_t _sdata;
extern uint32_t _edata;
extern uint32_t _sbss;
extern uint32_t _ebss;

int main(void);

void Reset_Handler(void) {
    uint32_t *source = &_sidata;
    for (uint32_t *target = &_sdata; target < &_edata; target++) {
        *target = *source;
        source++;
    }
    for (uint32_t *target = &_sbss; target < &_ebss; target++) {
        *target = 0;
    }
    main();
    while (true) {
    }
}

void Default_Handler(void) {
    while (true) {
    }
}

void NMI_Handler(void) __attribute__((weak, alias("Default_Handler")));
void HardFault_Handler(void) __attribute__((weak, alias("Default_Handler")));
void SVC_Handler(void) __attribute__((weak, alias("Default_Handler")));
void PendSV_Handler(void) __attribute__((weak, alias("Default_Handler")));
void SysTick_Handler(void) __attribute__((weak, alias("Default_Handler")));
void RTC_IRQHandler(void) __attribute__((weak, alias("Default_Handler")));
void EXTI0_1_IRQHandler(void) __attribute__((weak, alias("Default_Handler")));
void EXTI2_3_IRQHandler(void) __attribute__((weak, alias("Default_Handler")));

typedef void (*vector_handler)(void);

// Cortex-M0+ core vectors, then the STM32L072's 32 interrupts (RM0367 table 56).
__attribute__((section(".isr_vector"), used)) static const vector_handler vectors[16 + 32] = {
    (vector_handler)(uintptr_t)&_estack,
    Reset_Handler,
    NMI_Handler,
    HardFault_Handler,
    [11] = SVC_Handler,
    [14] = PendSV_Handler,
    [15] = SysTick_Handler,
    Default_Handler,     // 0 WWDG
    Default_Handler,     // 1 PVD
    RTC_IRQHandler,      // 2 RTC
    Default_Handler,     // 3 FLASH
    Default_Handler,     // 4 RCC_CRS
    EXTI0_1_IRQHandler,  // 5 EXTI0_1
    EXTI2_3_IRQHandler,  // 6 EXTI2_3
    Default_Handler,     // 7 EXTI4_15
    Default_Handler,     // 8 TSC
    Default_Handler,     // 9 DMA1_Channel1
    Default_Handler,     // 10 DMA1_Channel2_3
    Default_Handler,     // 11 DMA1_Channel4_5_6_7
    Default_Handler,     // 12 ADC1_COMP
    Default_Handler,     // 13 LPTIM1
    Default_Handler,     // 14 USART4_5
    Default_Handler,     // 15 TIM2
    Default_Handler,     // 16 TIM3
    Default_Handler,     // 17 TIM6_DAC
    Default_Handler,     // 18 TIM7
    Default_Handler,     // 19 reserved
    Default_Handler,     // 20 TIM21
    Default_Handler,     // 21 I2C3
    Default_Handler,     // 22 TIM22
    Default_Handler,     // 23 I2C1
    Default_Handler,     // 24 I2C2
    Default_Handler,     // 25 SPI1
    Default_Handler,     // 26 SPI2
    Default_Handler,     // 27 USART1
    Default_Handler,     // 28 USART2
    Default_Handler,     // 29 RNG_LPUART1
    Default_Handler,     // 30 reserved
    Default_Handler,     // 31 USB
};

// GCC may emit calls to these for struct copies and zeroing. The Makefile builds with
// -fno-tree-loop-distribute-patterns so these loops are not turned back into calls.
void *memset(void *target, int value, size_t size) {
    uint8_t *bytes = target;
    for (size_t i = 0; i < size; i++) {
        bytes[i] = (uint8_t)value;
    }
    return target;
}

void *memcpy(void *target, const void *source, size_t size) {
    uint8_t *target_bytes = target;
    const uint8_t *source_bytes = source;
    for (size_t i = 0; i < size; i++) {
        target_bytes[i] = source_bytes[i];
    }
    return target;
}
