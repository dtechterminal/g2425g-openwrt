#
# chan_en75xx: Asterisk channel driver for the EN75xx FXS line
# (/dev/en75xx-fxsN, created by kmod-en75xx-pcm once the DXS bridge runs
# in voice mode). Built out of tree against the feeds/telephony asterisk
# headers, from the same pinned airoha_voip commit as package en75xx-voip.
#
# Asterisk itself ships with its UCI switch off (asterisk.general.enabled
# = 0), so installing this package does not start anything at boot.
#
include $(TOPDIR)/rules.mk

PKG_NAME:=asterisk-chan-en75xx
PKG_RELEASE:=1

# Share the en75xx-voip source tarball (same commit, same file in dl/).
PKG_SOURCE_PROTO:=git
PKG_SOURCE_URL:=https://github.com/Sirherobrine23/airoha_voip.git
PKG_SOURCE_DATE:=2026-11-27
PKG_SOURCE_VERSION:=01cb43c19f3fd3b4b49d9e8fe03cb282b77eac15
PKG_SOURCE_SUBDIR:=en75xx-voip-2026.11.27~01cb43c1
PKG_SOURCE:=$(PKG_SOURCE_SUBDIR).tar.zst
PKG_MIRROR_HASH:=09c9365963137de39353956c3f5543a74cc1da28815c029b4ace564260ab4834
# The tarball's top directory is $(PKG_SOURCE_SUBDIR); unpack it below our own dir.
PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)/$(PKG_SOURCE_SUBDIR)

PKG_LICENSE:=GPL-2.0-only
PKG_MAINTAINER:=Ankur Pandey <ankurpandeyvns@gmail.com>

PKG_BUILD_DEPENDS:=asterisk
# Plain MIPS32, not MIPS16: runs for every 20 ms voice frame.
PKG_BUILD_FLAGS:=no-mips16

include $(INCLUDE_DIR)/package.mk

define Package/asterisk-chan-en75xx
  SUBMENU:=Telephony
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Asterisk channel driver for EN75xx FXS lines (chan_en75xx)
  URL:=https://github.com/Sirherobrine23/airoha_voip
  DEPENDS:=@TARGET_econet +asterisk +asterisk-bridge-simple +kmod-en75xx-pcm
endef

define Package/asterisk-chan-en75xx/description
 Exposes each /dev/en75xx-fxsN as an Asterisk channel of type EN75XX:
 dial tone, DTMF collection, ring, answer and hangup for an ordinary
 analog phone. Hook polling, ring cadence and G.711 stay in the kernel.
endef

define Package/asterisk-chan-en75xx/conffiles
/etc/asterisk/en75xx.conf
endef

CHAN_DIR:=$(PKG_BUILD_DIR)/openwrt/package/asterisk-chan-en75xx
UAPI_DIR:=$(PKG_BUILD_DIR)/include/uapi/linux

TARGET_CFLAGS += \
	-I$(STAGING_DIR)/usr/include \
	-I$(UAPI_DIR) \
	-fPIC -D_GNU_SOURCE -DAST_MODULE=\"chan_en75xx\" \
	-DAST_MODULE_SELF_SYM=__internal_chan_en75xx_self

# No MaxLinear/Skyworks binaries anywhere near this package.
define Build/Prepare
	$(call Build/Prepare/Default)
	rm -rf $(PKG_BUILD_DIR)/firmware
endef

define Build/Configure
endef

define Build/Compile
	$(TARGET_CC) $(TARGET_CFLAGS) -shared -o \
		$(PKG_BUILD_DIR)/chan_en75xx.so \
		$(CHAN_DIR)/src/chan_en75xx.c $(TARGET_LDFLAGS) -lm
endef

define Package/asterisk-chan-en75xx/install
	$(INSTALL_DIR) $(1)/usr/lib/asterisk/modules
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/chan_en75xx.so $(1)/usr/lib/asterisk/modules/
	$(INSTALL_DIR) $(1)/etc/asterisk
	$(INSTALL_DATA) $(CHAN_DIR)/src/en75xx.conf.sample $(1)/etc/asterisk/en75xx.conf
	$(INSTALL_DIR) $(1)/usr/share/asterisk-chan-en75xx
	$(INSTALL_DATA) $(CHAN_DIR)/src/extensions.conf.sample \
		$(1)/usr/share/asterisk-chan-en75xx/extensions.conf.sample
	$(INSTALL_DIR) $(1)/etc/init.d $(1)/etc/hotplug.d/misc
	$(INSTALL_BIN) $(CHAN_DIR)/files/en75xx-fxs-perms.init $(1)/etc/init.d/en75xx-fxs-perms
	$(INSTALL_DATA) $(CHAN_DIR)/files/50-en75xx-fxs $(1)/etc/hotplug.d/misc/50-en75xx-fxs
endef

$(eval $(call BuildPackage,asterisk-chan-en75xx))
