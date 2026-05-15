# Makefile — func_geoip.so (Asterisk 22 dialplan custom function)
#
# Build out-of-tree contra headers do Asterisk instalado:
#   sudo apt install asterisk-dev libmaxminddb-dev
#   make
#   sudo make install
#   asterisk -rx "module load func_geoip.so"

CC        ?= gcc
CFLAGS    ?= -O2 -fPIC -Wall -Wextra -Wno-unused-parameter -std=gnu11
ASTERISK_INCLUDE ?= /usr/include
LDFLAGS   ?= -shared
LIBS      := -lmaxminddb

MODULE    := func_geoip.so
SRC       := src/func_geoip.c
OBJ       := $(SRC:.c=.o)

MODULE_DIR := /usr/lib/asterisk/modules
CONFIG_DIR := /etc/asterisk

.PHONY: all clean install uninstall bench

all: $(MODULE) bench

$(MODULE): $(OBJ)
	$(CC) $(LDFLAGS) -o $@ $^ $(LIBS)

%.o: %.c
	$(CC) $(CFLAGS) -I$(ASTERISK_INCLUDE) -Isrc -c $< -o $@

install: $(MODULE)
	install -m 0644 $(MODULE) $(MODULE_DIR)/$(MODULE)
	install -m 0640 etc/func_geoip.conf $(CONFIG_DIR)/func_geoip.conf

uninstall:
	rm -f $(MODULE_DIR)/$(MODULE) $(CONFIG_DIR)/func_geoip.conf

bench: benchmarks/bench
benchmarks/bench: benchmarks/bench.c src/func_geoip.c
	$(CC) $(CFLAGS) -DSTANDALONE_BENCH -Isrc -o $@ benchmarks/bench.c $(LIBS) -lpthread

clean:
	rm -f $(MODULE) $(OBJ) benchmarks/bench
