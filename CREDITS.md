# Credits

adtc contains no code of others. This is where the facts it is built on come from.

- **Binary format:** see the credits of
  [DeviceTreeKit](https://github.com/pitayaOS/DeviceTreeKit), the package that reads and writes it.
- **Source text:** the comments, `/include/` and the general form follow the
  [Devicetree Specification](https://www.devicetree.org), chapter 6 (Apache-2.0). The rest is the
  author's own.
- **Command:** the options and messages follow dtc, the device tree compiler: its `--help`, its public
  manual, and how version 1.8.1 behaves when run. Its source code was not used.
- **Image4 payloads:** descriptions of the format on [The Apple Wiki](https://theapplewiki.com/wiki/IM4P_File_Format)
  and of the crate [img4-dump](https://docs.rs/crate/img4-dump/3.1.0).
- **LZSS:** the published source of XNU, `libkern/mkext.c` (Apple, after Haruhiko Okumura), for the data;
  the descriptions of img4-dump for the header.
- **LZFSE:** decoded by macOS's Compression framework.
