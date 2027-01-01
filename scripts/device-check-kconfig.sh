#!/usr/bin/env bash
# Check a kernel config against PhoneNode OS requirements.
#
# Usage: scripts/device-check-kconfig.sh <kernel .config | config.gz> [fragment]
#
#   <kernel config>  a .config, or a gzipped one such as /proc/config.gz
#                    (on the phone: adb pull /proc/config.gz, or read it over SSH)
#   [fragment]       defaults to device/common/phonenode.config
#
# Prints every line of the fragment the config does not meet, grouped by tier.
# Exit status: 0 if every "required" line is met, 1 if any is not, 2 on usage
# errors. Other tiers are reported but do not fail the check.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
config="${1:-}"
fragment="${2:-${script_dir}/../device/common/phonenode.config}"

if [[ -z "${config}" || ! -r "${config}" ]]; then
	echo "usage: $0 <kernel .config | config.gz> [fragment]" >&2
	exit 2
fi
if [[ ! -r "${fragment}" ]]; then
	echo "fragment not found: ${fragment}" >&2
	exit 2
fi

if gzip -t "${config}" 2>/dev/null; then
	read_config() { gzip -dc "${config}"; }
else
	read_config() { cat "${config}"; }
fi

# awk reads the kernel config first (NR==FNR), then the fragment.
read_config | tr -d '\r' | awk '
	NR == FNR {
		if (match($0, /^CONFIG_[A-Za-z0-9_]+=/)) {
			name = substr($0, 1, RLENGTH - 1)
			have[name] = substr($0, RLENGTH + 1)
		}
		next
	}
	{ sub(/\r$/, "") }
	/^# @tier / { tier = $3; if (!(tier in seen)) { seen[tier] = 1; order[++ntiers] = tier }; next }
	/^# CONFIG_[A-Za-z0-9_]+ is not set$/ {
		name = $2; total[tier]++
		if (name in have && have[name] != "n") {
			bad[tier] = bad[tier] "  " name "=" have[name] "   (must be off)\n"; nbad[tier]++
		}
		next
	}
	/^CONFIG_[A-Za-z0-9_]+=/ {
		eq = index($0, "="); name = substr($0, 1, eq - 1); want = substr($0, eq + 1)
		total[tier]++
		got = (name in have) ? have[name] : "(not set)"
		ok = (got == want) || (want == "m" && got == "y")
		if (!ok) {
			bad[tier] = bad[tier] "  " name "=" want "   (have " got ")\n"; nbad[tier]++
		}
		next
	}
	END {
		status = 0
		for (i = 1; i <= ntiers; i++) {
			t = order[i]
			printf "[%s] %d/%d met\n", t, total[t] - nbad[t], total[t]
			if (nbad[t]) printf "%s", bad[t]
			if (t == "required" && nbad[t]) status = 1
		}
		exit status
	}
' - "${fragment}"
