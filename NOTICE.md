# Notice, scope, and safety

## What this is
Independent interoperability/repair research on a device the author purchased.
It is published so other owners can **back up, understand, and recover** their own
units. Nothing here is affiliated with or endorsed by the vendor or by Allwinner.

## Firmware and trademarks
Any vendor firmware images, binaries, or filenames referenced are the property of
their respective owners (the vendor and upstream suppliers such as Allwinner). This
repository contains **documentation and analysis tooling**, not redistributed vendor
firmware. If you need the stock image, make your own dump from your own device using
the method in `docs/02-fel-backup.md`.

## Do NOT publish a raw dump of your unit
A full SPI-NOR dump of *your* device contains **per-unit identifiers**: Wi-Fi/Bluetooth
MAC addresses, radio calibration data, and the SoC's unique SID/serial. Treat your
`*.bin` dump as **private**. The scripts here take *your* dump as an argument; they do
not ship one.

## Risk
Flashing/writing firmware can permanently damage a device. The FEL **backup**
procedure documented here is read-only and does not write to the unit's flash
(it only writes a boot stub to a *removable SD card*). Any step that writes to the
device's flash is called out explicitly and is done **at your own risk** — always
have a verified backup first.

## Credentials
The `root` password documented here is derived from the firmware's own shipped hash
and is identical across units of this build; it is not a secret belonging to any
individual.
