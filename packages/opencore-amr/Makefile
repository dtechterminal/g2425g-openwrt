#
# Copyright (C) 2026 G-2425G OpenWrt port
#
# This is free software, licensed under the GNU General Public License v2.
#
# opencore-amr: the 3GPP AMR-NB and AMR-WB reference codecs, as packaged by
# the OpenCORE project. Ships libopencore-amrnb.so.0 and libopencore-amrwb.so.0.
#
# Needed on the G-2425G for IMS/VoLTE voice, where the media codec is AMR-NB:
#   - g2425g-ims (the native go-ims proxy) links libopencore-amrnb over FFI to
#     transcode AMR-NB <-> G.711 itself;
#   - asterisk-codec-amr (the fallback path) links it the same way.
#
# Licence: the OpenCORE AMR sources are the 3GPP reference implementation
# redistributed under the Apache License 2.0 (see the LICENSE file in the
# tarball). AMR-NB core patents are largely expired; this same library ships
# in Debian (libopencore-amrnb0) and Fedora. No commercial AMR licence is
# bundled or required by this package.
#
include $(TOPDIR)/rules.mk

PKG_NAME:=opencore-amr
PKG_VERSION:=0.1.6
PKG_RELEASE:=2

PKG_SOURCE:=$(PKG_NAME)-$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=@SF/opencore-amr
PKG_HASH:=483eb4061088e2b34b358e47540b5d495a96cd468e361050fae615b1809dc4a1

PKG_MAINTAINER:=G-2425G OpenWrt port
PKG_LICENSE:=Apache-2.0
PKG_LICENSE_FILES:=LICENSE

PKG_INSTALL:=1
PKG_BUILD_PARALLEL:=1
PKG_FIXUP:=autoreconf
# Plain MIPS32, not MIPS16: the codec is the hot loop of every AMR call.
PKG_BUILD_FLAGS:=no-mips16

include $(INCLUDE_DIR)/package.mk

ifeq ($(CONFIG_TARGET_econet_en7528),y)
  TARGET_CFLAGS += -mdsp
endif

define Package/libopencore-amrnb
  SECTION:=libs
  CATEGORY:=Libraries
  TITLE:=OpenCORE AMR-NB (narrowband) codec library
  URL:=https://opencore-amr.sourceforge.net/
  DEPENDS:=+libstdcpp
endef

define Package/libopencore-amrnb/description
  The 3GPP AMR narrowband speech codec (encoder + decoder), used by IMS/VoLTE.
endef

define Package/libopencore-amrwb
  SECTION:=libs
  CATEGORY:=Libraries
  TITLE:=OpenCORE AMR-WB (wideband) decoder library
  URL:=https://opencore-amr.sourceforge.net/
  DEPENDS:=+libstdcpp
endef

define Package/libopencore-amrwb/description
  The 3GPP AMR wideband speech decoder (decode only in OpenCORE).
endef

CONFIGURE_ARGS += \
	--enable-shared \
	--enable-static \
	--disable-examples

define Build/InstallDev
	$(INSTALL_DIR) $(1)/usr/include
	$(CP) $(PKG_INSTALL_DIR)/usr/include/opencore-amrnb $(1)/usr/include/
	$(CP) $(PKG_INSTALL_DIR)/usr/include/opencore-amrwb $(1)/usr/include/
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libopencore-amr*.{a,so*} $(1)/usr/lib/
	$(INSTALL_DIR) $(1)/usr/lib/pkgconfig
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/pkgconfig/opencore-amr*.pc $(1)/usr/lib/pkgconfig/
endef

define Package/libopencore-amrnb/install
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libopencore-amrnb.so.* $(1)/usr/lib/
endef

define Package/libopencore-amrwb/install
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/libopencore-amrwb.so.* $(1)/usr/lib/
endef

$(eval $(call BuildPackage,libopencore-amrnb))
$(eval $(call BuildPackage,libopencore-amrwb))
