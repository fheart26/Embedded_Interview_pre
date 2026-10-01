FILESEXTRAPATHS:prepend := "${THISDIR}/${PN}:"

# Enable host BIOS upgrade support in the image updater.
# This makes phosphor-image-updater start obmc-flash-host-bios@<id>.service
# for images whose MANIFEST has purpose=...Software.Version.VersionPurpose.Host
PACKAGECONFIG:append = " flash_bios"

SRC_URI:append = " \
    file://bios-update.sh \
    file://obmc-flash-host-bios@.service \
"

do_install:append() {
    install -d ${D}${sbindir}
    install -m 0755 ${WORKDIR}/bios-update.sh ${D}${sbindir}/bios-update.sh

    # Override the upstream placeholder unit installed by meson
    install -d ${D}${systemd_system_unitdir}
    install -m 0644 ${WORKDIR}/obmc-flash-host-bios@.service \
        ${D}${systemd_system_unitdir}/obmc-flash-host-bios@.service
}

FILES:${PN}-updater += "${sbindir}/bios-update.sh"

RDEPENDS:${PN}-updater += " \
    bash \
    mtd-utils \
    libgpiod-tools \
"
