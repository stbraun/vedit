# VEdit build tasks. Run "make help" for an overview (see README.md).

APP          := VEdit
APPDIR       ?= $(HOME)/Applications
VERSION_FILE := Config/Version.xcconfig
CURRENT      := $(shell sed -n 's/^MARKETING_VERSION = //p' $(VERSION_FILE))

# For "make bump": either VERSION=1.2.3, or PART=major|minor|patch.
VERSION ?=
PART    ?= patch

.PHONY: help build run test samples icon app install uninstall open bump version clean

help:
	@echo "make build      build the Swift package (debug)"
	@echo "make run        start VEdit from the sources (FILES=\"a.mov b.mov\" opens files)"
	@echo "make test       run the tests (creates the sample media first if needed)"
	@echo "make samples    create the sample media in Samples/ (needs ffmpeg)"
	@echo "make icon       redraw resrc/AppIcon.icns and resrc/AppIcon.png"
	@echo "make app        build dist/$(APP).app (release, signed ad hoc or with"
	@echo "                VEDIT_SIGN_IDENTITY)"
	@echo "make install    build it and install it as $(APPDIR)/$(APP).app"
	@echo "make uninstall  remove $(APPDIR)/$(APP).app"
	@echo "make open       open the installed app"
	@echo "make bump       raise the version ($(CURRENT)): PART=major|minor|patch"
	@echo "                (default patch) or VERSION=1.2.3; commits and tags"
	@echo "make version    print the current version"
	@echo "make clean      remove build output"

build:
	swift build

run:
	swift run $(APP) $(FILES)

test: Samples/sample.mov
	swift test

samples:
	scripts/make-sample.sh

Samples/sample.mov:
	scripts/make-sample.sh

icon:
	scripts/make-icon.sh

app:
	scripts/build_app.sh

install: app
	mkdir -p $(APPDIR)
	rm -rf $(APPDIR)/$(APP).app
	cp -R dist/$(APP).app $(APPDIR)/
	@echo "Installed $(APP) $(CURRENT) to $(APPDIR)"

uninstall:
	rm -rf $(APPDIR)/$(APP).app

open:
	open $(APPDIR)/$(APP).app

# Changes $(VERSION_FILE), commits and tags vX.Y.Z. Refuses to run on a dirty
# working tree.
bump:
	scripts/bump_version.sh $(if $(VERSION),$(VERSION),$(PART))

version:
	@echo $(CURRENT)

clean:
	rm -rf dist build
	swift package clean
