.PHONY: build editor icons mac mac-ui win win-test run site test

ifeq ($(OS),Windows_NT)
PYTHON ?= python
build: win
else
PYTHON ?= python3
build: mac
endif

editor:
	cd editor && npm ci && npm run build

site: editor
	node -e "const fs = require('node:fs'); fs.mkdirSync('docs/demo', { recursive: true }); fs.copyFileSync('editor/dist/index.html', 'docs/demo/index.html'); fs.copyFileSync('branding/logo.svg', 'docs/logo.svg');"

icons:
	$(PYTHON) branding/build-icons.py

ifeq ($(OS),Windows_NT)
mac mac-ui:
	@echo $@ requires macOS.
	@exit 1

run: build
	dotnet run --project windows/MarkiNotes --no-build
else
mac: editor
	mkdir -p macos/MarkiNotes/Resources/editor
	rsync -a --delete editor/dist/ macos/MarkiNotes/Resources/editor/
	cd macos && xcodegen generate
	cd macos && xcodebuild -scheme MarkiNotes -configuration Debug -destination 'platform=macOS,arch=$(shell uname -m)' -derivedDataPath ../build -skipPackagePluginValidation build
	# Refresh Launch Services when an incremental build updates bundle resources.
	touch build/Build/Products/Debug/MarkiNotes.app
	/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f build/Build/Products/Debug/MarkiNotes.app

mac-ui: mac
	cd macos && xcodebuild -scheme MarkiNotesUI -configuration Debug -destination 'platform=macOS,arch=$(shell uname -m)' -derivedDataPath ../build -skipPackagePluginValidation test

run: build
	open build/Build/Products/Debug/MarkiNotes.app
endif

win:
	dotnet build windows/MarkiNotes.slnx

win-test:
	dotnet test windows/MarkiNotes.Tests

test:
	cd editor && npm test
