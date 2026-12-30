SHELL := /bin/bash

ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
SDK  ?= $(ROOT)/.deps/ps5-payload-sdk
PB   ?= $(ROOT)/.deps/pacbrew/homebrew
PATH := /opt/homebrew/opt/llvm@22/bin:/opt/homebrew/opt/lld@22/bin:/opt/homebrew/bin:/usr/local/opt/llvm/bin:/usr/local/bin:$(PATH)

CC  := $(SDK)/bin/prospero-clang
CXX := $(SDK)/bin/prospero-clang++

ELF := $(ROOT)/dist/ps5-trophy-viewer.elf

PS5_CFLAGS   := -std=c11 -O2 -Wall -Wextra -DCURL_STATICLIB -I$(ROOT)/src -I$(PB)/include
PS5_CXXFLAGS := -std=c++20 -O2 -Wall -Wextra -DCURL_STATICLIB -I$(ROOT)/src -I$(PB)/include
PS5_LDFLAGS  := -L$(PB)/lib -lcurl -lpsl -lsqlite3 -lssl -lcrypto -lzstd -lz -lpthread \
                -lSceUserService -lSceIpmi -lSceAppInstUtil -lSceNetCtl -lSceNet

HOST_CC  ?= cc
HOST_CXX ?= c++
UNAME_S  := $(shell uname -s)
ifeq ($(UNAME_S),Darwin)
  HOST_SSL ?= $(shell for d in /opt/homebrew/opt/openssl /opt/homebrew/opt/openssl@3 /usr/local/opt/openssl /usr/local/opt/openssl@3; do [ -d "$$d/lib" ] && { echo "$$d"; break; }; done)
  HOST_CXXFLAGS := -std=c++20 -O2 -Wall -Wextra -I$(ROOT)/src -I$(HOST_SSL)/include
  HOST_LDFLAGS  := -L$(HOST_SSL)/lib -lcrypto -lsqlite3 -lpthread
else
  HOST_CXXFLAGS := -std=c++20 -O2 -Wall -Wextra -I$(ROOT)/src
  HOST_LDFLAGS  := -lcrypto -lsqlite3 -lpthread
endif

STRIP_TOOL ?= $(shell command -v llvm-strip || echo /opt/homebrew/opt/llvm@22/bin/llvm-strip)

.PHONY: all ps5 test clean

all: ps5

ps5: $(ELF)

$(ELF): $(ROOT)/src/main.cpp $(ROOT)/src/cJSON.c $(wildcard $(ROOT)/src/*.hpp)
	@mkdir -p $(ROOT)/dist $(ROOT)/build/ps5
	$(CC) $(PS5_CFLAGS) -c $(ROOT)/src/cJSON.c -o $(ROOT)/build/ps5/cJSON.o
	$(CXX) $(PS5_CXXFLAGS) -c $(ROOT)/src/main.cpp -o $(ROOT)/build/ps5/main.o
	$(CXX) $(ROOT)/build/ps5/main.o $(ROOT)/build/ps5/cJSON.o $(PS5_LDFLAGS) -o $@
	$(STRIP_TOOL) --strip-unneeded $@
	@ls -lh $@
	@file $@

test: $(ROOT)/tests/host_test.cpp $(ROOT)/src/cJSON.c $(wildcard $(ROOT)/src/*.hpp)
	@mkdir -p $(ROOT)/build/host
	$(HOST_CC) -std=c11 -O2 -c $(ROOT)/src/cJSON.c -o $(ROOT)/build/host/cJSON.o
	$(HOST_CXX) $(HOST_CXXFLAGS) -c $(ROOT)/tests/host_test.cpp -o $(ROOT)/build/host/host_test.o
	$(HOST_CXX) $(ROOT)/build/host/host_test.o $(ROOT)/build/host/cJSON.o $(HOST_LDFLAGS) -o $(ROOT)/build/host/host_test
	$(ROOT)/build/host/host_test

clean:
	rm -rf $(ROOT)/build $(ROOT)/dist
