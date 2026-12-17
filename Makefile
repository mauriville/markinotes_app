.PHONY: build editor icons mac mac-project mac-ui release-mac release-win win win-test run site test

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
mac mac-ui release-mac:
	@echo $@ requires macOS.
	@exit 1

release-win:
	powershell -NoProfile -ExecutionPolicy Bypass -File scripts/release-win.ps1

run: build
	dotnet run --project windows/MarkiNotes --no-build
else
release-win:
	@echo $@ requires Windows.
	@exit 1

mac-project: editor
	mkdir -p macos/MarkiNotes/Resources/editor
	rsync -a --delete editor/dist/ macos/MarkiNotes/Resources/editor/
	cd macos && xcodegen generate

mac: mac-project
	cd macos && xcodebuild -scheme MarkiNotes -configuration Debug -destination 'platform=macOS,arch=$(shell uname -m)' -derivedDataPath ../build -skipPackagePluginValidation build
	# Refresh Launch Services when an incremental build updates bundle resources.
	touch build/Build/Products/Debug/MarkiNotes.app
	/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f build/Build/Products/Debug/MarkiNotes.app

release-mac: mac-project
	bash scripts/release-mac.sh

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
