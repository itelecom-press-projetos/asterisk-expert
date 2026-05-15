# Makefile — res_config_redis (out-of-tree)
# Compila contra os headers de /usr/include/asterisk/ (asterisk-dev).
# Não requer árvore de fontes do Asterisk.

MODULE       := res_config_redis
SRC          := src/$(MODULE).c
OBJ          := src/$(MODULE).o
SO           := $(MODULE).so

ASTERISK_INC ?= /usr/include
MODDIR       ?= /usr/lib/asterisk/modules
CONFDIR      ?= /etc/asterisk

CC      ?= gcc
CFLAGS  := -Wall -Wextra -fPIC -O2 -DAST_MODULE=\"$(MODULE)\" \
           -D_GNU_SOURCE -I$(ASTERISK_INC) -Isrc
LDFLAGS := -shared
LDLIBS  := -lhiredis -lpthread

.PHONY: all clean install uninstall

all: $(SO)

$(SO): $(OBJ)
	$(CC) $(LDFLAGS) -o $@ $< $(LDLIBS)

$(OBJ): $(SRC) src/$(MODULE).h
	$(CC) $(CFLAGS) -c $(SRC) -o $@

install: $(SO)
	install -d $(DESTDIR)$(MODDIR)
	install -m 0644 $(SO) $(DESTDIR)$(MODDIR)/
	install -d $(DESTDIR)$(CONFDIR)
	install -m 0644 etc/res_config_redis.conf  $(DESTDIR)$(CONFDIR)/res_config_redis.conf.sample
	install -m 0644 etc/extconfig.conf.sample  $(DESTDIR)$(CONFDIR)/extconfig.conf.sample
	install -m 0644 etc/sorcery.conf.sample    $(DESTDIR)$(CONFDIR)/sorcery.conf.sample

uninstall:
	rm -f $(DESTDIR)$(MODDIR)/$(SO)
	rm -f $(DESTDIR)$(CONFDIR)/res_config_redis.conf.sample
	rm -f $(DESTDIR)$(CONFDIR)/extconfig.conf.sample
	rm -f $(DESTDIR)$(CONFDIR)/sorcery.conf.sample

clean:
	rm -f $(OBJ) $(SO)
