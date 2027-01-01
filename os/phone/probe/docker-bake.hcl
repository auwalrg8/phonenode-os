# Probe for task (a), see Dockerfile. Native platform, no emulation needed.
# Passes only if `final` is built on top of the named context (variant=phone).
variable "PROBE_DIR" {}

target "probe-base-phone" {
  context    = "${PROBE_DIR}"
  dockerfile = "base-phone.Dockerfile"
}

target "default" {
  context    = "${PROBE_DIR}"
  dockerfile = "Dockerfile"
  target     = "final"
  args       = { BASE_VARIANT = "-phone" }
  contexts   = { probe-base-phone = "target:probe-base-phone" }
  output     = ["type=cacheonly"]
}
