# adtc

Converts Apple device trees, the binary that iBoot hands to the kernel, to text and back. The
command line is that of `dtc`, the device tree compiler.

    adtc DeviceTree.im4p -o tree.dts     # binary to text
    adtc tree.dts -o tree.adt            # text to binary
    adtc -s -O dts a.adt                 # sorted, for comparing with another tree

A binary that is turned into text and back is the same, byte for byte. When the text cannot hold
something, adtc says so on standard error; see [Format.md](Format.md#what-the-text-cannot-hold).

adtc is not made or endorsed by Apple.

## Building

`swift build -c release`, on macOS with Swift 6.4 or later. This fetches the package
[DeviceTreeKit](https://github.com/pitayaOS/DeviceTreeKit), which reads and writes the binary format and
can be used on its own.

`adtc --help` lists the options. [Format.md](Format.md) describes the formats, the source text and the checks.

## License

Apache-2.0. [CREDITS.md](CREDITS.md) says where the knowledge of the formats comes from.
