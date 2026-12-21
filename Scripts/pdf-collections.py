from base64 import b64encode
from pathlib import Path
from re import DOTALL, findall
from textwrap import fill
from urllib.request import urlopen

revision = "2dd5e53fb74a01718b9dfd448a0d1cce6fff2aa5"
url = f"https://raw.githubusercontent.com/adobe-type-tools/mapping-resources-pdf/{revision}/pdf2unicode"
tables = {}
notices = []
for name in ("Japan1", "CNS1", "GB1", "Korea1"):
    with urlopen(f"{url}/Adobe-{name}-UCS2") as response:
        source = response.read().decode("ascii")
    notice = [line[13:].rstrip() for line in source.splitlines() if line.startswith("%%Copyright:")]
    notices.append(notice)
    codes = {}
    for kind, block in findall(r"beginbf(char|range)(.*?)endbf\1", source, flags=DOTALL):
        for line in block.strip().splitlines():
            fields = findall(r"<([0-9a-fA-F]+)>", line)
            assert len(fields) == (2 if kind == "char" else 3)
            first, last = int(fields[0], 16), int(fields[-2], 16)
            for code in range(first, last + 1):
                value = (int(fields[-1], 16) + code - first).to_bytes(len(fields[-1]) // 2, "big")
                value.decode("utf-16-be")
                assert code not in codes
                codes[code] = value
    table = bytearray()
    for code in range(max(codes) + 1):
        value = codes.get(code, b"")
        table.append(len(value))
        table.extend(value)
    tables[name] = fill(b64encode(table).decode("ascii"), width=120)

assert all(n[2:] == notices[0][2:] for n in notices)
license = "\n".join(dict.fromkeys(n[1] for n in notices)) + "\n" + "\n".join(notices[0][2:-1])
Path('Paintbrush/Adobe-PDF-Notice.txt').write_text(license + '\n')
swift = '''import Foundation

enum PDFCollections {
    static func mapping(_ name: String) -> [Int: String]? {
        switch name {
'''
for name in tables:
    swift += f'        case "{name}": return map{name}\n'
swift += '''        default: return nil
        }
    }

    private static func unpack(_ encoded: String) -> [Int: String]? {
        guard let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) else { return nil }
        var map: [Int: String] = [:], index = 0, code = 0
        while index < data.count {
            let length = Int(data[index])
            index += 1
            guard length.isMultiple(of: 2), length <= data.count - index else { return nil }
            if length > 0 {
                let units = stride(from: index, to: index + length, by: 2).map { UInt16(data[$0]) << 8 | UInt16(data[$0 + 1]) }
                map[code] = String(decoding: units, as: UTF16.self)
            }
            index += length
            code += 1
        }
        return map
    }
'''
for name, encoded in tables.items():
    swift += f'\n    private static let map{name} = unpack("""\n{encoded}\n""")\n'
swift += "}\n"
Path("Paintbrush/IO/PDFCollections.swift").write_text(swift)
