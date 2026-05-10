# Makefile — build out-of-tree do app_ai_ivr.so
#
# Uso:
#   make                build app_ai_ivr.so
#   make install        copia .so para /usr/lib/asterisk/modules/
#   make clean
#
# Pré: pacote asterisk-dev instalado (ou source-tree do Asterisk em ASTSRC)

ASTSRC      ?= /usr/include
ASTMODDIR   ?= /usr/lib/asterisk/modules
CC          ?= gcc

CFLAGS      := -Wall -Wextra -fPIC -O2 -g -std=gnu11 \
               -DAST_MODULE_SELF_SYM=__internal_app_ai_ivr_self \
               -I$(ASTSRC) -Isrc
LDFLAGS     := -shared -Wl,--as-needed
LIBS        := -lpthread

TARGET      := app_ai_ivr.so
SRC         := src/app_ai_ivr.c
OBJ         := $(SRC:.c=.o)

.PHONY: all install clean check

all: $(TARGET)

$(TARGET): $(OBJ)
	$(CC) $(LDFLAGS) -o $@ $^ $(LIBS)
	@echo "==> built $(TARGET)"

%.o: %.c
	$(CC) $(CFLAGS) -c -o $@ $<

install: $(TARGET)
	install -m 0644 $(TARGET) $(ASTMODDIR)/$(TARGET)
	@echo "==> installed to $(ASTMODDIR)"
	@echo "    rode 'asterisk -rx \"module load $(TARGET)\"'"

check: $(TARGET)
	@nm -D $(TARGET) | grep -E "(load_module|unload_module|ai_ivr_exec)" || \
	  (echo "symbols faltando" && exit 1)

clean:
	rm -f $(OBJ) $(TARGET)
