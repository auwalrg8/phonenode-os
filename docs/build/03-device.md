# M3: Booting on the Samsung test phone

> Status: not started. Target: **SM-G985F/DS** (Galaxy S20+, Exynos 990). Owner: Device-Kernel session.

## Safety plan
1. Back up the current ROM and partitions (TWRP backup if available).
2. Flash our image to the **recovery** partition only. `boot` keeps the working ROM.
3. Boot recovery with the hardware key combo. If it fails, reboot normally into the ROM.
4. Flash permanently only after repeated successful test boots.

## Tools
- Heimdall (open-source Odin replacement): `heimdall flash --RECOVERY boot.img`
- Download mode key combo: model-specific, TBD

## Steps
_To be filled in by Device-Kernel. The owner runs all flashing commands._
