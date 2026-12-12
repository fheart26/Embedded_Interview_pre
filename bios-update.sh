#!/bin/bash
##!/bin/bash
#!/bin/bash

SPI_DEV="1e631000.spi"
SPI_PATH="/sys/bus/platform/drivers/spi-aspeed-smc"

# When bound, the driver folder contains a link named after the device
if [ -e "$SPI_PATH/$SPI_DEV" ]; then
    echo "$SPI_DEV already bound to spi-aspeed-smc"
else
    echo "Binding $SPI_DEV to spi-aspeed-smc"
    echo -n "$SPI_DEV" > "$SPI_PATH/bind"
    sleep 1

    if [ -e "$SPI_PATH/$SPI_DEV" ]; then
        echo "Bind successful"
    else
        echo "Bind failed"
        exit 1
    fi
fi

DIR="$1"

if [ -z "$DIR" ] || [ ! -d "$DIR" ]; then
    echo "Invalid or missing directory: $DIR"
    exit 1
fi

bios_image=""

for f in "$DIR"/*.fd; do
    if [ -f "$f" ]; then
        bios_image=$(basename "$f")
        break
    fi
done

if [ -z "$bios_image" ]; then
    echo "No .fd file found in $DIR"
    exit 1
fi

IMAGE_FILE="$DIR/$bios_image"

echo "Bios image is $IMAGE_FILE"
# Host BIOS update for evb-ast2600.
# Invoked by obmc-flash-host-bios@<versionId>.service
#
# Usage: bios-update.sh <image-dir | versionId>
#

set -o pipefail

# ---- Platform config (override via /etc/default/bios-update) ---------------
BIOS_MTD_NAMES="pnor bios"          # mtd labels to look for in /proc/mtd
SPI_DEV="1e630000.spi"              # AST2600 SPI1 (host BIOS flash)
SPI_DRIVERS="spi-aspeed-smc aspeed-smc"
POWER_OFF_TIMEOUT=60                # seconds
# Optional BMC/host SPI mux GPIO: "<gpio-line-name> <value-for-BMC>"
# e.g. SPI_MUX_GPIO="BMC_SPI_SEL 1"  (not present on EVB)
SPI_MUX_GPIO=""
# -----------------------------------------------------------------------------

[ -f /etc/default/bios-update ] && . /etc/default/bios-update

log() { echo "bios-update: $*"; }
die() { echo "bios-update: ERROR: $*" >&2; cleanup; exit 1; }

CHASSIS_SVC="xyz.openbmc_project.State.Chassis"
CHASSIS_OBJ="/xyz/openbmc_project/state/chassis0"
CHASSIS_IF="xyz.openbmc_project.State.Chassis"

BOUND_DRIVER=""
MUX_SET=0

cleanup() {
    if [ -n "$BOUND_DRIVER" ]; then
        log "unbinding $SPI_DEV from $BOUND_DRIVER"
        echo -n "$SPI_DEV" > "/sys/bus/platform/drivers/$BOUND_DRIVER/unbind" 2>/dev/null
        BOUND_DRIVER=""
    fi
    if [ "$MUX_SET" -eq 1 ]; then
        set -- $SPI_MUX_GPIO
        local v=$(( 1 - $2 ))
        log "returning SPI mux to host ($1=$v)"
        gpioset "$(gpiofind "$1")=$v" 2>/dev/null
        MUX_SET=0
    fi
}
trap cleanup INT TERM

power_state() {
    busctl get-property "$CHASSIS_SVC" "$CHASSIS_OBJ" "$CHASSIS_IF" \
        CurrentPowerState 2>/dev/null | awk -F'"' '{print $2}' | awk -F. '{print $NF}'
}

host_power_off() {
    local st
    st=$(power_state)
    [ "$st" = "Off" ] && { log "host already off"; return 0; }

    log "host power state '$st', requesting off"
    busctl set-property "$CHASSIS_SVC" "$CHASSIS_OBJ" "$CHASSIS_IF" \
        RequestedPowerTransition s \
        "xyz.openbmc_project.State.Chassis.Transition.Off" \
        || die "failed to request chassis off"

    for _ in $(seq "$POWER_OFF_TIMEOUT"); do
        [ "$(power_state)" = "Off" ] && { log "host off"; return 0; }
        sleep 1
    done
    die "host did not power off within ${POWER_OFF_TIMEOUT}s"
}

find_mtd() {
    local n
    for n in $BIOS_MTD_NAMES; do
        grep "\"$n\"" /proc/mtd | cut -d: -f1 | head -n1 | grep . && return 0
    done
    return 1
}

bind_spi() {
    local d
    for d in $SPI_DRIVERS; do
        [ -d "/sys/bus/platform/drivers/$d" ] || continue
        [ -e "/sys/bus/platform/drivers/$d/$SPI_DEV" ] && return 0
        log "binding $SPI_DEV to $d"
        if echo -n "$SPI_DEV" > "/sys/bus/platform/drivers/$d/bind"; then
            BOUND_DRIVER="$d"
            sleep 1
            return 0
        fi
    done
    return 1
}

# ---- main -------------------------------------------------------------------
[ $# -eq 1 ] || die "usage: $0 <image-dir|versionId>"

IMG_DIR="$1"
[ -d "$IMG_DIR" ] || IMG_DIR="/tmp/images/$1"
[ -d "$IMG_DIR" ] || die "image dir not found: $1"

IMAGE=$(find "$IMG_DIR" -maxdepth 1 -type f \
        ! -name MANIFEST ! -name '*.sig' ! -name 'publickey' \
        ! -name '*.txt' | head -n1)
[ -n "$IMAGE" ] || die "no BIOS image in $IMG_DIR"
log "image: $IMAGE ($(stat -c %s "$IMAGE") bytes)"

host_power_off

if [ -n "$SPI_MUX_GPIO" ]; then
    set -- $SPI_MUX_GPIO
    log "switching SPI mux to BMC ($1=$2)"
    gpioset "$(gpiofind "$1")=$2" || die "failed to set SPI mux"
    MUX_SET=1
fi

MTD=$(find_mtd)
if [ -z "$MTD" ]; then
    bind_spi || die "cannot bind $SPI_DEV"
    MTD=$(find_mtd) || die "BIOS mtd ($BIOS_MTD_NAMES) not found"
fi

MTD_SIZE=$((16#$(grep "^$MTD:" /proc/mtd | awk '{print $2}')))
IMG_SIZE=$(stat -c %s "$IMAGE")
[ "$IMG_SIZE" -le "$MTD_SIZE" ] || \
    die "image ($IMG_SIZE) larger than /dev/$MTD ($MTD_SIZE)"

log "flashing /dev/$MTD"
flashcp -v "$IMAGE" "/dev/$MTD" || die "flashcp failed"

cleanup
log "BIOS update complete"
exit 0
--- a/drivers/soc/aspeed/aspeed-uart-routing.c
+++ b/drivers/soc/aspeed/aspeed-uart-routing.c
@@ -14,6 +14,11 @@
 /* register offsets */
 #define HICR9	0x98
 #define HICRA	0x9c
+
+#define HICRA_IO1_SEL		GENMASK(2, 0)	/* 0 = UART1 */
+#define HICR9_UART10_SEL	GENMASK(15, 12)	/* 0 = IO10 */
+#define HICR9_UART1_EN		BIT(4)		/* enable UART1 path (board specific) */
+
 /* attributes options */
 #define UART_ROUTING_IO1	"io1"
 #define UART_ROUTING_IO2	"io2"
@@ -540,6 +545,22 @@ static int aspeed_uart_routing_probe(struct platform_device *pdev)
 	if (rc)
 		return rc;
 
+	/*
+	 * Board default for AST2600 host serial console bridge:
+	 *   IO1  ← UART1
+	 *   UART10 ← IO10
+	 *   HICR9[4] enables the UART1 path (verified on this platform)
+	 */
+	if (of_device_is_compatible(dev->of_node, "aspeed,ast2600-uart-routing")) {
+		int ret;
+
+		ret = regmap_update_bits(uart_routing->map, HICRA, HICRA_IO1_SEL, 0);
+		if (ret)
+			dev_warn(dev, "failed to set HICRA IO1←UART1: %d\n", ret);
+
+		ret = regmap_update_bits(uart_routing->map, HICR9,
+					 HICR9_UART10_SEL | HICR9_UART1_EN,
+					 HICR9_UART1_EN);
+		if (ret)
+			dev_warn(dev, "failed to set HICR9 UART10/UART1_EN: %d\n", ret);
+	}
+
 	dev_set_drvdata(dev, uart_routing);


{
    "gpio_configs": [
        {
            "Name": "PowerOut",
            "LineName": "POWER_OUT",
            "Type": "GPIO",
            "Polarity": "ActiveLow"
        },
        {
            "Name": "PowerOk",
            "LineName": "PS_PWROK",
            "Type": "GPIO",
            "Polarity": "ActiveHigh"
        },
        {
            "Name": "ResetOut",
            "LineName": "RESET_OUT",
            "Type": "GPIO",
            "Polarity": "ActiveLow"
        },
        {
            "Name": "PostComplete",
            "LineName": "POST_COMPLETE",
            "Type": "GPIO",
            "Polarity": "ActiveHigh"
        }
    ],
    "timing_configs": {
        "PowerPulseMs": 4000,
        "ForceOffPulseMs": 15000,
        "ResetPulseMs": 500,
        "PowerCycleMs": 5000,
        "PsPowerOKWatchdogMs": 8000,
        "GracefulPowerOffS": 300,
        "WarmResetCheckMs": 500,
        "PowerOffSaveMs": 7000
    }
}
