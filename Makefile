SHELL := /bin/bash

.PHONY: build run install test clean

build:
	./scripts/build.sh

run: build
	open build/PlanMeter.app

install:
	./scripts/install.sh

test:
	./scripts/test.sh

clean:
	rm -rf build .build
