#
# Copyright (C) 2026 G-2425G OpenWrt port
#
# This is free software, licensed under the GNU General Public License v2.
#
# vo-amrwbenc: VisualOn's AMR-WB encoder (from Android), packaged by the
# OpenCORE project. OpenCORE's own libopencore-amrwb only decodes AMR-WB,
# so asterisk-codec-amrwb takes its encoder from here.
#
# Licence: Apache License 2.0 (COPYING and NOTICE in the tarball). AMR-WB
# is a patent-pooled codec; as with AMR-NB and EVS, users are responsible
# for any codec licensing that applies to their use.
#
include $(TOPDIR)/rules.mk

PKG_NAME:=vo-amrwbenc
PKG_VERSION:=0.1.3
PKG_RELEASE:=1

PKG_SOURCE:=$(PKG_NAME)-$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=@SF/opencore-amr/vo-amrwbenc
PKG_HASH:=5652b391e0f0e296417b841b02987d3fd33e6c0af342c69542cbb016a71d9d4e

PKG_MAINTAINER:=G-2425G OpenWrt port
PKG_LICENSE:=Apache-2.0
PKG_LICENSE_FILES:=COPYING NOTICE

PKG_INSTALL:=1
PKG_BUILD_PARALLEL:=1
PKG_FIXUP:=autoreconf
# Plain MIPS32, not MIPS16: the encoder is the hot loop of every AMR-WB call.
PKG_BUILD_FLAGS:=no-mips16

include $(INCLUDE_DIR)/package.mk

define Package/libvo-amrwbenc
  SECTION:=libs
  CATEGORY:=Libraries
  TITLE:=VisualOn AMR-WB (wideband) encoder library
  URL:=https://sourceforge.net/projects/opencore-amr/
endef

define Package/libvo-amrwbenc/description
  The AMR-WB wideband speech encoder from Android (VisualOn). Pairs with
  libopencore-amrwb, which decodes.
endef

# no ARM assembly on MIPS: the portable C code
CONFIGURE_ARGS += \
	--enable-shared \
	--enable-static \
	--disable-armv5e \
	--disable-armv7neon \
	--disable-example

define Build/InstallDev
	$(INSTALL_DIR) $(1)/usr/include
	$(CP) $(PKG_INSTALL_DIR)/usr/include/vo-amrwbenc $(1)/usr/include/
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libvo-amrwbenc.{a,so*} $(1)/usr/lib/
	$(INSTALL_DIR) $(1)/usr/lib/pkgconfig
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/pkgconfig/vo-amrwbenc.pc $(1)/usr/lib/pkgconfig/
endef

define Package/libvo-amrwbenc/install
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libvo-amrwbenc.so.* $(1)/usr/lib/
endef

$(eval $(call BuildPackage,libvo-amrwbenc))
