# adtc

Converts Apple device trees, the binary that iBoot hands to the kernel, to text and back. The
command line is that of `dtc`, the device tree compiler.

    adtc DeviceTree.im4p -o tree.dts     # binary to text
    adtc tree.dts -o tree.adt            # text to binary
    adtc -s -O dts a.adt                 # sorted, for comparing with another tree

A binary that is turned into text and back is the same, byte for byte. When the text cannot hold
something, adtc says so on standard error; see [below](#what-the-text-cannot-hold).

adtc is not made or endorsed by Apple.

## Building

`swift build -c release`, on macOS with Swift 6.4 or later. This fetches the package
[DeviceTreeKit](https://github.com/pitayaOS/DeviceTreeKit), which reads and writes the binary format and
can be used on its own.

## Formats

| Name   |        |                                                                         |
|--------|--------|-------------------------------------------------------------------------|
| `dts`  | in, out | source text, described below                                           |
| `adt`  | in, out | the binary                                                             |
| `im4p` | in     | an image4 payload with the binary: plain, or compressed with LZSS or LZFSE |

Without `-I` the input's format is taken from its content. Without `-O`, text becomes a binary and
everything else becomes text. Encrypted payloads cannot be read.

`adtc --help` lists the options. Those of `dtc` that mean nothing for these trees (`-V`, `-R`, `-b`, `-H`,
`-@`, `-L`, `-A`), `-T`, and its other formats are refused with the reason. The exit code is 0 for
success, 1 for a failure, and 2 if a check that `-E` made an error finds something and `-f` is not given.

## Source text

    /dts-v1/;

    device-tree {
        name = "device-tree";
        compatible = "Example1,1", "Example";
        #address-cells = <0x2>;
        mac-address = [00 11 22 33 44 55];
        model-number = "ABC"/32;
        serial-number = placeholder("syscfg/SrNm/0x20,zeroes/0x20");
        no-value;

        cpus {
            name = "cpus";
        };
    };

It resembles the DTS of the Devicetree Specification, but is not the same: `dtc` does not read it.

**File.** `/dts-v1/;`, then one root node. Comments are `// ...` and `/* ... */`. `/include/ "file"` puts
another file in its place; it is looked for beside the including file, then in the directories of `-i`.
All included files together may have 64 MiB.

**Nodes.** `word { properties, then child nodes };`. The binary keeps a node's name in the property
`name`, and only that property counts. The word before `{` is for the reader and is not stored. adtc
writes the name there, or `unknown` if there is none, and `_` for characters that a word cannot have. It
warns when the word and the property differ. The root may also be written as `/`.

**Properties.** `name = value;`, or `name;` for an empty value. Names have up to 31 of the characters
`A-Z a-z 0-9 - _ . , # @ + :`. Order is kept, and the same name may occur twice.

**Values.** One or more of these, with commas between them; their bytes follow one another:

| Text                | Bytes                                                                       |
|---------------------|-----------------------------------------------------------------------------|
| `"text"`            | the text and a NUL. `\"`, `\\`, `\n` (line feed) and `\t` (tab) are the only escapes |
| `<0x10 16>`         | 32-bit numbers, hexadecimal or decimal, stored **little-endian**            |
| `[00 1f]`, `[001f]` | the bytes themselves, two hexadecimal digits each                           |

**Lengths.** `/n` after the last string fills the whole value with zeros up to `n` bytes: `"a", "b"/8` is
`a`, NUL, `b` and five NULs. All lengths of a file together may add 16 MiB; `--max-fill` changes that.

**Placeholders.** `placeholder("text")` stands alone as a value. It sets the flag, the top bit of the
length, that marks a value which iBoot replaces, for example with a serial number. With `/n` inside the
parentheses the value has `n` bytes; one less than the text with its NUL leaves the NUL out.

### How adtc chooses the form of a value

The binary does not say what a value means. adtc takes the first form that fits:

1. `placeholder(...)`, if the flag is set
2. strings, if the value is printable, non-empty ASCII strings, each with its NUL, and then only zeros.
   Not for a property named `reg`, and not for a single string of one character
3. `<...>`, if the length is a multiple of 4
4. `[...]`

The choice only affects how the text looks. A 64-bit number appears as two cells, the low half first.

### What the text cannot hold

adtc writes the text, warns, and exits with 0 if a binary has

- bytes after the tree, after a property's name in its field, or nonzero padding
- property names with other characters, which are written as `_`
- the flag on an empty value, or on a value that is not one printable string

Two cases are errors or need an option: a binary with a property name that is not valid UTF-8 is refused,
and text whose lengths add more than 16 MiB of zeros is read only with `--max-fill`.

## Checks

`-W name` and `-E name` make a check a warning or an error; `no-` before the name switches that off. All
are warnings at first.

- `duplicate_node_names`: two children of a node have the same name
- `duplicate_property_names`: two properties of a node have the same name
- `name_properties`: a node has no name, or not the one before its `{`

## License

Apache-2.0. [CREDITS.md](CREDITS.md) says where the knowledge of the formats comes from.
