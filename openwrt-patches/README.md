# OpenWrt patches for the Nokia G-2425G

The port's OpenWrt changes, exported from the local `nokia-g2425g` branch with
`git format-patch`. They apply on top of upstream openwrt/openwrt `main` at:

    1887aaf81978cca4972659635b80b5ce4c227eb5  (2026-11-30 realtek: eth: enable the RTL838x CPU port in its MAC register)

To rebuild the tree:

    git clone https://github.com/openwrt/openwrt.git openwrt
    cd openwrt
    git checkout -b nokia-g2425g 1887aaf81978cca4972659635b80b5ce4c227eb5
    git am ../openwrt-patches/*.patch
    ln -s ../configs/files files          # test overlay: early SSH, bootcount
    cp ../configs/g2425g-test.diffconfig .config && make defconfig

The flash tools in tools/flash must be built first (`make -C tools/flash files`),
because the image ships /usr/sbin/g2425g-bootflag from the overlay.
