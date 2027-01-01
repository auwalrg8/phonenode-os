# Bake file for the PhoneNode OS -phone rootfs (docs/build/02-phone-variant.md).
#
# Run through scripts/os-build-phone.sh, which fills in the variables below
# (absolute paths, and pins read from upstream's umbrelos.Dockerfile).
#
# Two linked targets: `umbrelos-phone` builds upstream's own Dockerfile,
# unmodified, with BASE_VARIANT=-phone. Its `FROM umbrelos-base-phone` is
# resolved from the named context, which is our `umbrelos-base-phone` target.

variable "REPO_ROOT" {}
variable "DEVICE_KERNEL_DIR" {}
variable "OUTPUT_TAR" {}
variable "DEBIAN_VERSION" {}
variable "DEBIAN_IMAGE_SNAPSHOT_DATE" {}
variable "DEBIAN_IMAGE_DIGEST" {}
variable "APT_SNAPSHOT_DATE" {}
variable "SOURCE_DATE_EPOCH" {}
variable "TAR_SOURCE_DATE_EPOCH" {}
variable "USB_FUNCTION" {
  default = "ncm"
}

group "default" {
  targets = ["umbrelos-phone"]
}

target "umbrelos-base-phone" {
  context    = "${REPO_ROOT}/os/phone"
  dockerfile = "umbrelos-base-phone.Dockerfile"
  platforms  = ["linux/arm64"]
  contexts = {
    upstream-os   = "${REPO_ROOT}/upstream/umbrel/packages/os"
    phone-overlay = "${REPO_ROOT}/os/phone/overlay"
    device-kernel = "${DEVICE_KERNEL_DIR}"
  }
  args = {
    DEBIAN_VERSION             = "${DEBIAN_VERSION}"
    DEBIAN_IMAGE_SNAPSHOT_DATE = "${DEBIAN_IMAGE_SNAPSHOT_DATE}"
    DEBIAN_IMAGE_DIGEST        = "${DEBIAN_IMAGE_DIGEST}"
    APT_SNAPSHOT_DATE          = "${APT_SNAPSHOT_DATE}"
    SOURCE_DATE_EPOCH          = "${SOURCE_DATE_EPOCH}"
    USB_FUNCTION               = "${USB_FUNCTION}"
  }
}

target "umbrelos-phone" {
  # Same context and target as upstream build.sh's build_root_fs().
  context    = "${REPO_ROOT}/upstream/umbrel"
  dockerfile = "packages/os/umbrelos.Dockerfile"
  target     = "umbrelos"
  platforms  = ["linux/arm64"]
  args = {
    BASE_VARIANT = "-phone"
  }
  contexts = {
    umbrelos-base-phone = "target:umbrelos-base-phone"
  }
  output = ["type=tar,dest=${OUTPUT_TAR},source-date-epoch=${TAR_SOURCE_DATE_EPOCH}"]
}
