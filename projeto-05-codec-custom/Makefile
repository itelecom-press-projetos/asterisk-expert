# Makefile — codec_custom.so (out-of-tree)
#
# Compila contra os headers públicos do asterisk-dev (/usr/include/asterisk).
# Não exige árvore de fontes — apenas pacotes:
#   apt-get install asterisk-dev pkg-config build-essential
#
# Alvos:
#   make             → build local (./codec_custom.so)
#   make install     → instala em /usr/lib/asterisk/modules/
#   make load        → CLI: `asterisk -rx "module load codec_custom.so"`
#   make unload      → CLI: `asterisk -rx "module unload codec_custom.so"`
#   make reload      → unload + load (útil em dev)
#   make clean       → remove .o e .so
#
# Variáveis úteis:
#   ASTERISK_INC=/opt/asterisk-22/include   (build out-of-source)
#   MODDIR=/usr/local/lib/asterisk/modules  (instalação custom)
#   DESTDIR=/tmp/stage                       (packaging)

MODULE       := codec_custom
SRC          := src/$(MODULE).c
OBJ          := src/$(MODULE).o
SO           := $(MODULE).so

ASTERISK_INC ?= /usr/include
MODDIR       ?= /usr/lib/asterisk/modules
CONFDIR      ?= /etc/asterisk

# pkg-config asterisk não existe oficialmente; fallback manual para
# include path. Se você tem `pkgconf asterisk` (Debian sid), troque
# a linha abaixo por: $(shell pkg-config --cflags asterisk).
AST_CFLAGS   := -I$(ASTERISK_INC)

CC      ?= gcc
CFLAGS  := -Wall -Wextra -fPIC -O2 -std=gnu11 \
           -DAST_MODULE=\"$(MODULE)\" -DAST_MODULE_SELF_SYM=__internal_$(MODULE)_self \
           -D_GNU_SOURCE $(AST_CFLAGS) -Isrc
LDFLAGS := -shared
LDLIBS  := -lpthread -lm

.PHONY: all clean install uninstall load unload reload

all: $(SO)

$(SO): $(OBJ)
	$(CC) $(LDFLAGS) -o $@ $< $(LDLIBS)

$(OBJ): $(SRC) src/$(MODULE).h
	$(CC) $(CFLAGS) -c $(SRC) -o $@

install: $(SO)
	install -d $(DESTDIR)$(MODDIR)
	install -m 0644 $(SO) $(DESTDIR)$(MODDIR)/
	install -d $(DESTDIR)$(CONFDIR)
	install -m 0644 etc/codec_custom.conf $(DESTDIR)$(CONFDIR)/codec_custom.conf.sample

uninstall:
	rm -f $(DESTDIR)$(MODDIR)/$(SO)
	rm -f $(DESTDIR)$(CONFDIR)/codec_custom.conf.sample

# Conveniência de dev: assume Asterisk já rodando + módulo instalado.
load:
	asterisk -rx "module load $(SO)"

unload:
	asterisk -rx "module unload $(SO)"

reload: unload load

clean:
	rm -f $(OBJ) $(SO)
