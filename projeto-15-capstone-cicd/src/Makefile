# src/Makefile - app_capstone.so out-of-tree
#
# Compila app_capstone.c + func_capstone.c em UM unico .so.
# Razao: ambos compartilham counters atomicos via simbolos extern.
# Ver capitulo 40 do livro "Asterisk 22 Especialista" (iTelecom Press)
# para discussao da decisao 1-modulo vs split-by-domain.

MODULE       := app_capstone
SO           := $(MODULE).so
OBJS         := app_capstone.o func_capstone.o

ASTERISK_INC ?= /usr/include
MODDIR       ?= /usr/lib/asterisk/modules

CFLAGS  := -Wall -Wextra -Werror=implicit-function-declaration \
           -fPIC -O2 -g -std=gnu11 \
           -DAST_MODULE=\"$(MODULE)\" \
           -DAST_MODULE_SELF_SYM=__internal_$(MODULE)_self \
           -I$(ASTERISK_INC)
LDFLAGS := -shared

.PHONY: all install uninstall clean lint

all: $(SO)

$(SO): $(OBJS)
	$(CC) $(LDFLAGS) $(OBJS) -o $@

%.o: %.c
	$(CC) $(CFLAGS) -c $< -o $@

install: $(SO)
	install -m 0644 $(SO) $(MODDIR)/$(SO)
	asterisk -rx "module load $(SO)" 2>/dev/null || \
	  echo "(asterisk nao rodando - $(SO) sera carregado no proximo start)"

uninstall:
	asterisk -rx "module unload $(SO)" 2>/dev/null || true
	rm -f $(MODDIR)/$(SO)

lint:
	cppcheck --enable=warning,performance,portability \
	         --error-exitcode=2 --inline-suppr -q $(OBJS:.o=.c)

clean:
	rm -f $(OBJS) $(SO)
