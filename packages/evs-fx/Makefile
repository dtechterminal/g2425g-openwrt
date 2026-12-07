#
# libevs-fx: the 3GPP EVS speech codec (TS 26.441) from 3GPP's fixed-point
# C code (TS 26.452 v16.4.0), built as a shared library with a small
# frame-at-a-time API for RTP (src/evs.h). Used by asterisk-codec-evs.
#
# The EN7528 has no FPU, so the floating-point reference (TS 26.443) is far
# too slow; the fixed-point code with LTO and the DSP ASE basic operators
# (src/basop_mips.h, bit-exact with basop32.c) encodes and decodes a 13.2
# kbit/s wideband call in about 62% of one VPE.
#
# Licence: the 3GPP source carries no licence text of its own. EVS is a
# patent-pooled codec: users are responsible for any codec licensing that
# applies where they use it. The wrapper (src/) is GPL-2.0-only.
#
include $(TOPDIR)/rules.mk

PKG_NAME:=evs-fx
PKG_VERSION:=16.4.0
PKG_RELEASE:=1

PKG_SOURCE:=26452-j00.zip
PKG_SOURCE_URL:=https://www.3gpp.org/ftp/Specs/archive/26_series/26.452/
PKG_HASH:=94e619df28562d420ad5aeda70f62cecc70543a395f206ec49dad5bb09e75568
# the code zip inside the specification zip
EVS_CODE_ZIP:=26452-i00_ANSI-C_source_code.zip

PKG_MAINTAINER:=G-2425G OpenWrt port
PKG_LICENSE:=3GPP-EVS GPL-2.0-only
# Plain MIPS32 with LTO: the codec is the hot loop of every EVS call
PKG_BUILD_FLAGS:=no-mips16 lto
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk

# -O2 as benchmarked (the target default is -Os, about 25% slower here)
TARGET_CFLAGS += -O2
ifeq ($(CONFIG_TARGET_econet_en7528),y)
  TARGET_CFLAGS += -mdsp
endif

define Package/libevs-fx
  SECTION:=libs
  CATEGORY:=Libraries
  TITLE:=3GPP EVS codec (fixed-point)
  URL:=https://www.3gpp.org/DynaReport/26452.htm
  DEPENDS:=
endef

define Package/libevs-fx/description
  The 3GPP Enhanced Voice Services codec (encoder + decoder, all bit rates,
  RTP payload formats of TS 26.445 Annex A), from 3GPP's fixed-point code,
  for HD voice (VoLTE/IMS "HD+"). Patent-pooled: users are responsible for
  any codec licensing that applies where they use it.
endef

define Build/Prepare
	rm -rf $(PKG_BUILD_DIR) $(PKG_BUILD_DIR).spec
	mkdir -p $(PKG_BUILD_DIR).spec
	unzip -q -o -d $(PKG_BUILD_DIR).spec $(DL_DIR)/$(PKG_SOURCE) $(EVS_CODE_ZIP)
	unzip -q -o -d $(PKG_BUILD_DIR).spec $(PKG_BUILD_DIR).spec/$(EVS_CODE_ZIP)
	mv $(PKG_BUILD_DIR).spec/c-code $(PKG_BUILD_DIR)
	rm -rf $(PKG_BUILD_DIR).spec
	$(CP) ./src/basop_mips.h $(PKG_BUILD_DIR)/basic_op/
	mkdir -p $(PKG_BUILD_DIR)/shim
	$(CP) ./src/* $(PKG_BUILD_DIR)/shim/
	$(Build/Patch)
endef

define Build/Configure
endef

# CFLAGS/LDFLAGS go through the environment: on the make command line they
# would replace the include paths src/Makefile adds
define Build/Compile
	CFLAGS="$(TARGET_CFLAGS) $(TARGET_CPPFLAGS)" LDFLAGS="$(TARGET_LDFLAGS)" \
		$(MAKE) $(PKG_JOBS) -C $(PKG_BUILD_DIR) -f shim/Makefile SHIM=shim CC="$(TARGET_CC)"
endef

define Build/InstallDev
	$(INSTALL_DIR) $(1)/usr/include $(1)/usr/lib
	$(CP) $(PKG_BUILD_DIR)/shim/evs.h $(1)/usr/include/evs-fx.h
	$(CP) $(PKG_BUILD_DIR)/libevs-fx.so* $(1)/usr/lib/
endef

define Package/libevs-fx/install
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_BUILD_DIR)/libevs-fx.so.* $(1)/usr/lib/
endef

$(eval $(call BuildPackage,libevs-fx))
