#
# easycwmpd: the CWMP (TR-069) client core of EasyCwmp 1.8.6, with
# microxml built in. Only the daemon is packaged; the data model script
# (/usr/sbin/easycwmp), its config and init script come from
# g2425g-cwmp. Pinned upstream commits; our changes are in patches/:
# build fix, no secrets in logs, config dir from the environment,
# connection-request hardening, an RPC policy hook ("guard") and a
# session state file. See notes/research/voice-tr069.md.
#
include $(TOPDIR)/rules.mk

PKG_NAME:=easycwmp
PKG_VERSION:=1.8.6
PKG_RELEASE:=1

PKG_SOURCE_PROTO:=git
PKG_SOURCE_URL:=https://github.com/pivasoftware/easycwmp.git
PKG_SOURCE_DATE:=2019-12-17
PKG_SOURCE_VERSION:=6094b8676bf59e25277958a8291d8fc673251311
PKG_MIRROR_HASH:=9f98c86b574edb5187a5e2af7b8af730a186f1ad7440a335657e7dd9e31ed2ce

PKG_LICENSE:=GPL-2.0-or-later LGPL-2.0-only
PKG_LICENSE_FILES:=COPYING microxml/COPYING
PKG_MAINTAINER:=Ankur Pandey <ankurpandeyvns@gmail.com>

include $(INCLUDE_DIR)/package.mk

MICROXML_DATE:=2018-06-14
MICROXML_VERSION:=80a15162f3a8318c70e8688d8ecbfc38676bd9a2
MICROXML_FILE:=microxml-$(subst -,.,$(MICROXML_DATE))~$(call version_abbrev,$(MICROXML_VERSION)).tar.zst

define Download/microxml
  PROTO:=git
  URL:=https://github.com/pivasoftware/microxml.git
  SOURCE_DATE:=$(MICROXML_DATE)
  SOURCE_VERSION:=$(MICROXML_VERSION)
  FILE:=$(MICROXML_FILE)
  SUBDIR:=microxml
  MIRROR_HASH:=b5c9d86bb88045fe47fe4672efd8fa4541081b00c4311bebab387f50d2baf1c7
endef
$(eval $(call Download,microxml))

define Package/easycwmp
  SECTION:=net
  CATEGORY:=Network
  TITLE:=EasyCwmp TR-069 client daemon (easycwmpd)
  URL:=https://github.com/pivasoftware/easycwmp
  DEPENDS:=+libubus +libuci +libubox +libjson-c +libcurl
endef

define Package/easycwmp/description
 easycwmpd, the CWMP (TR-069) client core of EasyCwmp: Inform sessions
 with the ACS over HTTP(S) via libcurl, the connection-request listener
 and the RPC engine. The data model is an external script
 (/usr/sbin/easycwmp), provided here by g2425g-cwmp.
endef

define Build/Prepare
	$(call Build/Prepare/Default)
	$(TAR) -C $(PKG_BUILD_DIR) -xf $(DL_DIR)/$(MICROXML_FILE)
	$(CP) ./files/microxml-config.h $(PKG_BUILD_DIR)/microxml/config.h
endef

define Build/Configure
endef

EASYCWMP_CFLAGS:= \
	-D_GNU_SOURCE -DJSONC \
	-DPACKAGE_NAME=\"easycwmpd\" -DPACKAGE_VERSION=\"$(PKG_VERSION)\" \
	-I$(PKG_BUILD_DIR)/microxml \
	-Wno-parentheses -Wno-unused-function -Wno-unused-variable \
	-Wno-unused-label

define Build/Compile
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_CPPFLAGS) $(EASYCWMP_CFLAGS) \
		-o $(PKG_BUILD_DIR)/easycwmpd \
		$(PKG_BUILD_DIR)/src/*.c $(PKG_BUILD_DIR)/microxml/mxml-*.c \
		$(TARGET_LDFLAGS) -luci -lubox -lubus -lcurl -ljson-c
endef

define Package/easycwmp/install
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/easycwmpd $(1)/usr/sbin/
endef

$(eval $(call BuildPackage,easycwmp))
