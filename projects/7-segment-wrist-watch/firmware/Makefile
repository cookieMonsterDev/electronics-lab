# make         firmware: build/watch.elf and build/watch.bin
# make test    unit tests of the watch logic, on this computer
# make sim     terminal simulator of the watch, on this computer
# make flash   flash build/watch.bin over USB DFU; see README.md for entering the bootloader

ARM_CC := arm-none-eabi-gcc
OBJCOPY := arm-none-eabi-objcopy
SIZE := arm-none-eabi-size
HOST_CC := cc

BUILD := build
CMSIS := $(BUILD)/cmsis
# Pinned releases, checked against cmsis.sha256 after download.
CMSIS_DEVICE_URL := https://raw.githubusercontent.com/STMicroelectronics/cmsis_device_l0/v1.9.4/Include
CMSIS_CORE_URL := https://raw.githubusercontent.com/ARM-software/CMSIS_5/5.9.0/CMSIS/Core/Include
CMSIS_DEVICE_HEADERS := stm32l072xx.h system_stm32l0xx.h
CMSIS_CORE_HEADERS := core_cm0plus.h cmsis_version.h cmsis_compiler.h cmsis_gcc.h mpu_armv7.h

LOGIC_SOURCES := src/watch.c src/buttons.c src/calendar.c
FIRMWARE_SOURCES := src/startup.c src/main.c src/board.c $(LOGIC_SOURCES)
FIRMWARE_OBJECTS := $(FIRMWARE_SOURCES:src/%.c=$(BUILD)/arm/%.o)

WARNINGS := -Wall -Wextra -Wshadow -Werror
ARM_FLAGS := -mcpu=cortex-m0plus -mthumb -std=c11 -Os -g -ffreestanding \
	-ffunction-sections -fdata-sections -fno-tree-loop-distribute-patterns \
	-DSTM32L072xx -Isrc -isystem $(CMSIS) $(WARNINGS)
LINK_FLAGS := -nostdlib -T stm32l072cz.ld -Wl,--gc-sections -Wl,-Map,$(BUILD)/watch.map \
	-Wl,--print-memory-usage -Wl,--no-warn-rwx-segments
HOST_FLAGS := -std=c11 -O1 -g -Isrc $(WARNINGS) -fsanitize=address,undefined

.PHONY: all test sim flash clean

all: $(BUILD)/watch.bin

$(CMSIS)/.verified: cmsis.sha256
	mkdir -p $(CMSIS)
	for header in $(CMSIS_DEVICE_HEADERS); do curl -fsSL -o $(CMSIS)/$$header $(CMSIS_DEVICE_URL)/$$header || exit 1; done
	for header in $(CMSIS_CORE_HEADERS); do curl -fsSL -o $(CMSIS)/$$header $(CMSIS_CORE_URL)/$$header || exit 1; done
	cd $(CMSIS) && shasum -a 256 -c ../../cmsis.sha256
	touch $@

$(BUILD)/arm/%.o: src/%.c $(CMSIS)/.verified
	mkdir -p $(dir $@)
	$(ARM_CC) $(ARM_FLAGS) -MMD -c $< -o $@

$(BUILD)/watch.elf: $(FIRMWARE_OBJECTS) stm32l072cz.ld
	$(ARM_CC) $(ARM_FLAGS) $(FIRMWARE_OBJECTS) $(LINK_FLAGS) -lgcc -o $@

$(BUILD)/watch.bin: $(BUILD)/watch.elf
	$(OBJCOPY) -O binary $< $@
	$(SIZE) $<

$(BUILD)/host/watch-tests: tests/watch-tests.c $(LOGIC_SOURCES) src/*.h
	mkdir -p $(dir $@)
	$(HOST_CC) $(HOST_FLAGS) tests/watch-tests.c $(LOGIC_SOURCES) -o $@

$(BUILD)/host/watch-sim: sim/watch-sim.c $(LOGIC_SOURCES) src/*.h
	mkdir -p $(dir $@)
	$(HOST_CC) $(HOST_FLAGS) sim/watch-sim.c $(LOGIC_SOURCES) -o $@

test: $(BUILD)/host/watch-tests
	$<

sim: $(BUILD)/host/watch-sim
	$<

flash: $(BUILD)/watch.bin
	dfu-util -a 0 -s 0x08000000:leave -D $<

clean:
	rm -rf $(BUILD)

-include $(FIRMWARE_OBJECTS:.o=.d)
