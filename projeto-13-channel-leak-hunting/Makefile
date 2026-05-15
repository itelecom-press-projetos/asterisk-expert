#
# Makefile — projeto-13-channel-leak-hunting
#
# Build out-of-tree de dois módulos didáticos:
#   - app_leaky_demo.so        (com leak deliberado)
#   - app_leaky_demo_fixed.so  (versão corrigida)
#
# Pré-requisitos:  asterisk-dev >= 22.0
#

ASTERISK_INCLUDE ?= /usr/include
ASTERISK_MOD_DIR ?= /usr/lib/asterisk/modules

CC      ?= gcc
CFLAGS  ?= -Wall -Wextra -O2 -fPIC -g \
           -DAST_MODULE=\"app_leaky_demo\" \
           -I$(ASTERISK_INCLUDE)
LDFLAGS ?= -shared

SRC_DIR := src
BUILD   := build

LEAKY_OBJ := $(BUILD)/app_leaky_demo.so
FIXED_OBJ := $(BUILD)/app_leaky_demo_fixed.so

.PHONY: all clean install install-leaky install-fixed help

all: $(LEAKY_OBJ) $(FIXED_OBJ)
	@echo "==> Built: $(LEAKY_OBJ)"
	@echo "==> Built: $(FIXED_OBJ)"

$(BUILD):
	@mkdir -p $(BUILD)

$(LEAKY_OBJ): $(SRC_DIR)/app_leaky_demo.c | $(BUILD)
	$(CC) $(CFLAGS) -DAST_MODULE=\"app_leaky_demo\" $(LDFLAGS) -o $@ $<

$(FIXED_OBJ): $(SRC_DIR)/app_leaky_demo_fixed.c | $(BUILD)
	$(CC) $(CFLAGS) -DAST_MODULE=\"app_leaky_demo\" $(LDFLAGS) -o $@ $<

install: install-leaky

install-leaky: $(LEAKY_OBJ)
	install -m 0644 $(LEAKY_OBJ) $(ASTERISK_MOD_DIR)/app_leaky_demo.so
	@echo "==> Instalado (LEAKY): $(ASTERISK_MOD_DIR)/app_leaky_demo.so"
	@echo "    asterisk -rx 'module load app_leaky_demo.so'"

install-fixed: $(FIXED_OBJ)
	install -m 0644 $(FIXED_OBJ) $(ASTERISK_MOD_DIR)/app_leaky_demo.so
	@echo "==> Instalado (FIXED como app_leaky_demo.so): troca atômica"

clean:
	rm -rf $(BUILD)

help:
	@echo "Targets:"
	@echo "  all            Compila ambos os módulos (default)"
	@echo "  install-leaky  Instala versão BUGADA (para reprodução)"
	@echo "  install-fixed  Instala versão CORRIGIDA"
	@echo "  clean          Remove build/"
