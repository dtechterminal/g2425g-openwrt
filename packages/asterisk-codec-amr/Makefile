#
# Copyright (C) 2026 G-2425G OpenWrt port
#
# This is free software, licensed under the GNU General Public License v2.
#
# asterisk-codec-amr: native AMR-NB codec + format modules for Asterisk, from
# Alexander Traud's asterisk-amr (codec_amr, res_format_attr_amr), linked to
# opencore-amr. Needed for the native IMS path, where the IMS leg is AMR-NB and
# must transcode to G.711 on the FXS leg.
#
# Produces: codec_amr.so, res_format_attr_amr.so in /usr/lib/asterisk/modules.
#
# Licences: Traud's glue is public-domain (Unlicense); the codec itself is
# OpenCORE AMR (Apache-2.0, 3GPP reference). AMR-NB core patents are largely
# expired; opencore-amr ships in Debian/Fedora. Nothing here needs a commercial
# AMR licence.
#
# ============================= IMPORTANT ===================================
# These modules CANNOT be built purely out of tree. Traud's codec_amr.patch
# patches the Asterisk SOURCE (include/asterisk/format_cache.h, main/
# format_cache.c, main/codec_builtin.c, main/rtp_engine.c) to register the
# ast_format_amr / ast_format_amrwb global format objects and the RTP payload
# map; build_tools.patch patches configure.ac/menuselect/makeopts. Confirmed by
# compiling the sources against Asterisk 23.2.2 headers in this tree:
#   res_format_attr_amr.c -> 'ast_format_amr'/'ast_format_amrwb' undeclared
#   codec_amr.c           -> needs <vo-amrwbenc/enc_if.h> (AMR-WB encoder)
#
# So the real integration is a PATCH to the telephony feed's Asterisk, and
# Traud's patches target Asterisk 13 and MUST be rebased to 23.2.2 (the four
# main/ files have diverged a lot across ten majors). For Jio (AMR-NB only) the
# AMR-WB paths and the libvo-amrwbenc dependency can be dropped, shrinking the
# rebase. This rebase is UNVERIFIED and must be done + tested ON THE BOX
# (`module load codec_amr.so`, `core show codecs` lists amr, a G.711<->AMR
# transcode). Until then this package is NOT enabled in the test diffconfig.
# See notes/research/ims-voice.md for the rebase plan.
# ===========================================================================
#
include $(TOPDIR)/rules.mk

PKG_NAME:=asterisk-codec-amr
PKG_VERSION:=2026.05
PKG_RELEASE:=1

PKG_SOURCE_PROTO:=git
PKG_SOURCE_URL:=https://github.com/traud/asterisk-amr.git
PKG_SOURCE_VERSION:=420ab33f236e15955351e45bf9fbb256228afe21
PKG_SOURCE_DATE:=2026-05-01
PKG_MIRROR_HASH:=skip
# Plain MIPS32, not MIPS16: runs for every 20 ms voice frame.
PKG_BUILD_FLAGS:=no-mips16

PKG_MAINTAINER:=G-2425G OpenWrt port
PKG_LICENSE:=Unlicense Apache-2.0
PKG_LICENSE_FILES:=LICENSE

# The modules must be built as part of a PATCHED Asterisk (see above), so this
# package depends on asterisk being built first; the asterisk-tree patches live
# in ./patches-asterisk (to be rebased to 23.2.2) and are applied to the
# asterisk feed source, not here.
PKG_BUILD_DEPENDS:=asterisk

include $(INCLUDE_DIR)/package.mk

AST_VERSION:=23.2.2
AST_DIR:=$(BUILD_DIR)/asterisk-$(AST_VERSION)

define Package/asterisk-codec-amr
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=Telephony
  TITLE:=Asterisk AMR-NB codec and format modules (needs patched Asterisk)
  URL:=https://github.com/traud/asterisk-amr
  DEPENDS:=asterisk +libopencore-amrnb
endef

define Package/asterisk-codec-amr/description
  codec_amr.so + res_format_attr_amr.so for IMS/VoLTE AMR-NB transcoding.
  Requires the companion format-cache/codec-builtin/rtp-engine patches to be
  applied to the Asterisk source (rebased from Traud's Asterisk-13 patches).
  Loaded on demand. Verify on the box before relying on it.
endef

# Out-of-tree compile of the two modules. This SUCCEEDS only once the asterisk
# feed has been patched to declare ast_format_amr (format_cache). Kept here so
# that, after the rebase, a single `make package/asterisk-codec-amr/compile`
# produces the .so. AMR-NB only (no vo-amrwbenc): the WB paths in codec_amr.c
# are expected to be #if 0'd by the NB-only rebase patch.
define Build/Compile
	$(TARGET_CC) $(TARGET_CFLAGS) \
		-I$(AST_DIR)/include -I$(PKG_BUILD_DIR)/include -I$(STAGING_DIR)/usr/include \
		-DAST_MODULE='"codec_amr"' -DAST_MODULE_SELF_SYM=__internal_codec_amr_self \
		-DWITHOUT_AMRWB=1 -D_GNU_SOURCE -fPIC -std=gnu11 -O2 -shared \
		-Wl,-soname,codec_amr.so -o $(PKG_BUILD_DIR)/codec_amr.so \
		$(PKG_BUILD_DIR)/codecs/codec_amr.c \
		-L$(STAGING_DIR)/usr/lib -lopencore-amrnb
	$(TARGET_CC) $(TARGET_CFLAGS) \
		-I$(AST_DIR)/include -I$(PKG_BUILD_DIR)/include -I$(STAGING_DIR)/usr/include \
		-DAST_MODULE='"res_format_attr_amr"' -DAST_MODULE_SELF_SYM=__internal_res_format_attr_amr_self \
		-DWITHOUT_AMRWB=1 -D_GNU_SOURCE -fPIC -std=gnu11 -O2 -shared \
		-Wl,-soname,res_format_attr_amr.so -o $(PKG_BUILD_DIR)/res_format_attr_amr.so \
		$(PKG_BUILD_DIR)/res/res_format_attr_amr.c
endef

define Package/asterisk-codec-amr/install
	$(INSTALL_DIR) $(1)/usr/lib/asterisk/modules
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/codec_amr.so $(1)/usr/lib/asterisk/modules/
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/res_format_attr_amr.so $(1)/usr/lib/asterisk/modules/
endef

$(eval $(call BuildPackage,asterisk-codec-amr))
