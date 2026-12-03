# PawnIO modules

Signed PawnIO modules that the CPU temperature helper loads. They are copied
unchanged from the PawnIO.Modules release `0.2.11`:

- Release: https://github.com/namazso/PawnIO.Modules/releases/tag/0.2.11
  (`release_0_2_11.zip`)
- Source: https://github.com/namazso/PawnIO.Modules (`IntelMSR.p`,
  `AMDFamily17.p`, `Echo.p`)
- Licence: GNU LGPL 2.1, see `COPYING`

| File | SHA-256 | Use |
|------|---------|-----|
| `IntelMSR.bin` | `d6ed85d65ab17a22f813ef98207d6d537155ee2ded5976a21cb48413c9b92e5f` | Intel: reads the thermal MSRs |
| `AMDFamily17.bin` | `dae74615761b78bdf064dfb3e136252ddcc6fc727d88f14738d0e5800d427a91` | AMD family 17h and later: reads the SMN temperature register |
| `Echo.bin` | `96cb194cbbf1bd3ced0c0d5e2ac8ec55a5f8964b305dac005a30ac9b72787696` | `--pawnio-test` only: checks that the driver runs modules |

The helper refuses a module whose SHA-256 is not the one pinned in
`src/core/sensor.zig`, so replacing a file here means updating that pin too.

The PawnIO driver itself is not included: users install it from
https://pawnio.eu. TrafficMonitor talks to it only through its documented
IOCTL interface.
