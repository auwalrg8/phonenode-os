# Licensing

## Summary

| Component | License | Where |
|---|---|---|
| umbrelOS (umbreld, UI, OS build) | PolyForm Noncommercial 1.0.0 | `upstream/umbrel/` |
| PhoneNode OS changes and scripts | PolyForm Noncommercial 1.0.0 | everything outside `upstream/` |
| Linux kernel, device trees | GPL-2.0 (mostly) | per device, `device/<model>/` |
| Firmware blobs | vendor licenses, often redistributable only in limited ways | per device. Don't commit blobs without checking. |
| Umbrel apps | each app's own license | pulled at runtime from the app store |

We use one license for the whole repo because our main work (the phone build variant) is a modification of umbrelOS. A separate permissive license for our parts would cause confusion.

## What PolyForm Noncommercial allows

- Personal, research, hobby and other noncommercial use
- Modifying the software and distributing it, as long as it stays noncommercial

## What we must do

1. Ship the license text (or its URL) with every copy: [LICENSE](../LICENSE).
2. Keep every `Required Notice:` line and copyright notice ([NOTICE.md](../NOTICE.md)).
3. Never sell PhoneNode OS, preloaded phones or paid access, and never use it in a business.

## Trademarks

The license covers copyright, not trademarks. "PhoneNode OS" is our name. We say we *run* umbrelOS, never that we *are* Umbrel. No Umbrel logo in our branding.

## Wording in public posts

umbrelOS is **source-available** (PolyForm Noncommercial), not OSI "open source". Use "source-available" or "noncommercial license" when describing it.

## References

- License: https://polyformproject.org/licenses/noncommercial/1.0.0
- Umbrel License FAQ: https://github.com/getumbrel/umbrel/wiki/License-FAQ
