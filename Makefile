.PHONY: build editor mac win run test

build: mac

editor:
	cd editor && npm ci && npm run build

mac: editor
	mkdir -p macos/MarkiNotes/Resources/editor
	rsync -a --delete editor/dist/ macos/MarkiNotes/Resources/editor/
	cd macos && xcodegen generate
	cd macos && xcodebuild -scheme MarkiNotes -configuration Debug -destination 'platform=macOS,arch=$(shell uname -m)' -derivedDataPath ../build -skipPackagePluginValidation build

run: build
	open build/Build/Products/Debug/MarkiNotes.app

win:
	dotnet build windows/MarkiNotes.slnx

test:
	cd editor && npm test
