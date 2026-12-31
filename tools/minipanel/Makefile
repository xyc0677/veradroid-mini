# SPDX-License-Identifier: GPL-3.0-or-later
# Cross-compile vdminipanel for ARMv7 Kindle (Cortex-A9, zero hardware SDIV/UDIV).
# Expected build environment: vdcross-legacy:gcc5-glibc219 on build host.

CROSS ?= arm-linux-gnueabihf-
CC := $(CROSS)gcc
OBJDUMP := $(CROSS)objdump
STRIP := $(CROSS)strip

FBINK_DIR ?= $WORK/rel-2025-build/fbink-build
FBINK_LIB ?= $(FBINK_DIR)/Release/libfbink.a

CFLAGS := -O2 -static -mcpu=cortex-a9 -std=gnu99 -Wall -Wextra -Werror \
          -I$(FBINK_DIR) -I$(FBINK_DIR)/stb -ffunction-sections -fdata-sections
LDFLAGS := -static -Wl,--gc-sections
LDLIBS := $(FBINK_LIB) -lm

TARGET := vdminipanel
SRC := vdminipanel.c

.PHONY: all clean check-idiv test

all: $(TARGET)

$(TARGET): $(SRC) touchmap.h panelcfg.h
	$(CC) $(CFLAGS) -o $@ $(SRC) $(LDFLAGS) $(LDLIBS)
	$(STRIP) --strip-debug $@

check-idiv: $(TARGET)
	@cnt=$$($(OBJDUMP) -d $(TARGET) | grep -cE '\b[su]div\b' || true); \
	echo "IDIV_COUNT=$$cnt"; \
	test "$$cnt" -eq 0

# 本地（电脑上）跑极速面板触摸换算（#385）与配置步进解析（#490）测试，用本机编译器
HOSTCC ?= cc
test:
	$(HOSTCC) -std=gnu99 -Wall -Wextra -Werror -o touchmap_test touchmap_test.c
	./touchmap_test
	$(HOSTCC) -std=gnu99 -Wall -Wextra -Werror -o panelcfg_test panelcfg_test.c
	./panelcfg_test

clean:
	rm -f $(TARGET) touchmap_test panelcfg_test
