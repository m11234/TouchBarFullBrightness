APP_NAME    := TouchBarFullBrightness
BUNDLE_DIR  := build/$(APP_NAME).app
MACOS_DIR   := $(BUNDLE_DIR)/Contents/MacOS
RES_DIR     := $(BUNDLE_DIR)/Contents/Resources
BINARY      := $(MACOS_DIR)/$(APP_NAME)
SRC         := src/TouchBarFullBrightness.m
PLIST       := resources/Info.plist

CC          := clang
CFLAGS      := -O2 -Wall -Wextra -Wno-unused-parameter -fobjc-arc
FRAMEWORKS  := -framework Cocoa -framework CoreGraphics

.PHONY: all build universal clean

all: build

build: $(BINARY)

$(BINARY): $(SRC) $(PLIST)
	@mkdir -p "$(MACOS_DIR)" "$(RES_DIR)"
	cp "$(PLIST)" "$(BUNDLE_DIR)/Contents/Info.plist"
	cp "$(SRC)" "$(RES_DIR)/TouchBarFullBrightness.m"
	$(CC) $(CFLAGS) $(FRAMEWORKS) "$(SRC)" -o "$(BINARY)"
	codesign --force --deep --sign - "$(BUNDLE_DIR)"

universal: $(SRC) $(PLIST)
	@mkdir -p "$(MACOS_DIR)" "$(RES_DIR)"
	cp "$(PLIST)" "$(BUNDLE_DIR)/Contents/Info.plist"
	cp "$(SRC)" "$(RES_DIR)/TouchBarFullBrightness.m"
	$(CC) $(CFLAGS) -arch arm64 -arch x86_64 $(FRAMEWORKS) "$(SRC)" -o "$(BINARY)"
	codesign --force --deep --sign - "$(BUNDLE_DIR)"

clean:
	rm -rf build
