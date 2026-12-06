.PHONY: build editor icons mac mac-ui win run test

build: mac

editor:
	cd editor && npm ci && npm run build

icons:
	python3 branding/build-icons.py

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

win:
	dotnet build windows/MarkiNotes.slnx

test:
	cd editor && npm test
