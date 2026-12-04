.PHONY: build run

build:
	cd editor-web && npm ci && npm run build
	xcodegen generate
	xcodebuild -scheme MarkiNotes -configuration Debug -destination 'platform=macOS,arch=$(shell uname -m)' -derivedDataPath build -skipPackagePluginValidation build

run: build
	open build/Build/Products/Debug/MarkiNotes.app
