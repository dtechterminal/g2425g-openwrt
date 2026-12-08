#
# g2425g-dxs-firmware: build-time hook for the MaxLinear PEF32001 blobs
# used by the Nokia G-2425G FXS port (package g2425g-fxs).
#
# The blobs are MaxLinear binaries and are never committed or downloaded.
# This package copies them from a directory on the build host, the output
# of fxs/tools/extract-dxs-firmware.sh run on the owner's own stock backup:
#
#   fxs/tools/extract-dxs-firmware.sh backups/mtd-.../mtd3_rootfs.bin DIR
#   G2425G_DXS_FIRMWARE_DIR=DIR make ...       (or set the menuconfig string)
#
# DIR must contain airoha-voice/DXS_FW.bin and airoha-voice/DXS_BBD_IBB12.bin.
# If the package is selected and the files are missing, or their SHA-256
# differs from the stock G-2425G-A copies, the build stops with an error.
# Leave the package unselected for an image without blobs; the g2425g-fxs
# init script then refuses every mode except "identify", and the files can
# be copied to /lib/firmware/airoha-voice/ on the box instead.
# After changing DIR, run "make package/g2425g-dxs-firmware/clean".
#
# An image built with this package contains the blobs: keep it private.
#
include $(TOPDIR)/rules.mk

PKG_NAME:=g2425g-dxs-firmware
PKG_VERSION:=2.1.0
PKG_RELEASE:=1
PKG_LICENSE:=Proprietary
PKG_MAINTAINER:=Ankur Pandey <ankurpandeyvns@gmail.com>

PKG_CONFIG_DEPENDS:=CONFIG_G2425G_DXS_FIRMWARE_DIR

include $(INCLUDE_DIR)/package.mk

define Package/g2425g-dxs-firmware
  SECTION:=firmware
  CATEGORY:=Firmware
  TITLE:=MaxLinear PEF32001 PRAM + IBB12 BBD from the owner's stock image
  DEPENDS:=@TARGET_econet
  PKGARCH:=all
endef

define Package/g2425g-dxs-firmware/description
 Installs DXS_FW.bin and DXS_BBD_IBB12.bin into /lib/firmware/airoha-voice
 from a build-host directory (G2425G_DXS_FIRMWARE_DIR). Nothing is
 downloaded. Fails the build when the files are absent.
endef

define Package/g2425g-dxs-firmware/config
  config G2425G_DXS_FIRMWARE_DIR
	string "Directory with airoha-voice/DXS_FW.bin and DXS_BBD_IBB12.bin"
	depends on PACKAGE_g2425g-dxs-firmware
	default ""
	help
	  Output directory of fxs/tools/extract-dxs-firmware.sh. The
	  G2425G_DXS_FIRMWARE_DIR environment variable overrides it.
endef

# Stock G-2425G-A /lib/modules/lantiq copies (fxs.md §2.5).
DXS_FW_SHA256:=708f929decc967544c03295dbc7601ec6eda24c7197166d1d757afcabf3dd882
DXS_BBD_SHA256:=6d4573c8aaf20c4e1e912ed638d8952ba21c7808fc3653ccf52ce652193a2be2

# The blob names and where they go: package g2425g-fxs, whose init script
# loads them (files/firmware.list: the DXS firmware, then the BBD
# coefficients, paired with the two pins above in that order;
# files/fxs.env: FW_DIR).
FXS_FILES:=../g2425g-fxs/files
DXS_NAMES:=$(shell cat $(FXS_FILES)/firmware.list 2>/dev/null)
DXS_DIR:=$(shell sed -n 's/^FW_DIR=//p' $(FXS_FILES)/fxs.env 2>/dev/null)
DXS_CHECK:=$(word 1,$(DXS_NAMES)):$(DXS_FW_SHA256) $(word 2,$(DXS_NAMES)):$(DXS_BBD_SHA256)

DXS_FW_SRC:=$(or $(G2425G_DXS_FIRMWARE_DIR),$(call qstrip,$(CONFIG_G2425G_DXS_FIRMWARE_DIR)))

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
endef

define Build/Configure
endef

define Build/Compile
	@if [ -z "$(DXS_FW_SRC)" ]; then \
		echo "g2425g-dxs-firmware: no firmware directory. Run fxs/tools/extract-dxs-firmware.sh" >&2; \
		echo "on the stock backup and set G2425G_DXS_FIRMWARE_DIR (or CONFIG_G2425G_DXS_FIRMWARE_DIR)," >&2; \
		echo "or deselect g2425g-dxs-firmware. The blobs are never downloaded." >&2; \
		exit 1; \
	fi
	@if [ "$(words $(DXS_NAMES))" != 2 ] || [ -z "$(DXS_DIR)" ]; then \
		echo "g2425g-dxs-firmware: cannot read the blob names and directory from $(FXS_FILES)" >&2; \
		exit 1; \
	fi
	@for f in $(DXS_CHECK); do \
		n=$$$${f%%:*}; want=$$$${f#*:}; p="$(DXS_FW_SRC)/airoha-voice/$$$$n"; \
		[ -f "$$$$p" ] || { echo "g2425g-dxs-firmware: missing $$$$p" >&2; exit 1; }; \
		got=$$$$(sha256sum "$$$$p" | cut -d' ' -f1); \
		[ "$$$$got" = "$$$$want" ] || { echo "g2425g-dxs-firmware: $$$$p has SHA-256 $$$$got, expected $$$$want" >&2; exit 1; }; \
		cp "$$$$p" $(PKG_BUILD_DIR)/; \
	done
endef

define Package/g2425g-dxs-firmware/install
	$(INSTALL_DIR) $(1)$(DXS_DIR)
	$(INSTALL_DATA) $(addprefix $(PKG_BUILD_DIR)/,$(DXS_NAMES)) $(1)$(DXS_DIR)/
endef

$(eval $(call BuildPackage,g2425g-dxs-firmware))
