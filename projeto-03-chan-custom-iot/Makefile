# Makefile — chan_custom.so
# Build out-of-tree do módulo Asterisk 22 com libwebsockets.

ASTERISK_INCLUDE ?= /usr/include
LWS_LIBS         := $(shell pkg-config --libs libwebsockets)
LWS_CFLAGS       := $(shell pkg-config --cflags libwebsockets)

CC      ?= gcc
CFLAGS   = -Wall -Wextra -O2 -fPIC -DAST_MODULE=\"chan_custom\" \
           -I$(ASTERISK_INCLUDE) -Isrc $(LWS_CFLAGS)
LDFLAGS  = -shared $(LWS_LIBS) -lpthread

OBJS     = src/chan_custom.o

MODDIR  ?= /usr/lib/asterisk/modules
CONFDIR ?= /etc/asterisk

all: chan_custom.so

chan_custom.so: $(OBJS)
	$(CC) $(LDFLAGS) -o $@ $(OBJS)

%.o: %.c
	$(CC) $(CFLAGS) -c $< -o $@

install: chan_custom.so
	install -m 644 chan_custom.so $(MODDIR)/
	install -m 644 etc/chan_custom.conf $(CONFDIR)/

uninstall:
	rm -f $(MODDIR)/chan_custom.so
	rm -f $(CONFDIR)/chan_custom.conf

clean:
	rm -f src/*.o chan_custom.so

.PHONY: all install uninstall clean
