import base64
import json
import plistlib
import sqlite3
import struct
import sys
import tempfile

def value(tag, data):
    return b"4-tP" + tag[::-1] + struct.pack("<I", len(data)) + data

with tempfile.NamedTemporaryFile() as file:
    db = sqlite3.connect(file.name)
    db.executescript("""
        CREATE TABLE document_info (key, value);
        CREATE TABLE document_layers (id, identifier, parent_identifier, index_at_parent, type);
        CREATE TABLE layer_info (layer_id, key, value);
        CREATE TABLE layer_tiles (layer_id, identifier, timestamp, size, format, metadata);
        CREATE TABLE storable_info (identifier, timestamp, content_uti, layer_identifier, user_data, options);
        INSERT INTO document_layers VALUES (1, 'test', NULL, 0, 1);
        INSERT INTO storable_info VALUES ('OriginalContentSource', zeroblob(8), 'public.png', 'test', NULL, 0);
    """)
    db.execute("INSERT INTO document_info VALUES ('size', ?)", (value(b"BDSz", struct.pack("<QQ", 40, 30)),))
    db.executemany("INSERT INTO layer_info VALUES (1, ?, ?)", [
        ("name", value(b"Strn", struct.pack("<I", 4) + b"Test")),
        ("position", value(b"PTPt", struct.pack(">dd", 20, 15))),
        ("size", value(b"PTSz", struct.pack(">dd", 40, 30))),
        ("flags", value(b"UI64", struct.pack("<Q", 65))),
    ])
    if "--text" in sys.argv:
        uid = plistlib.UID
        objects = ["$null", {"NSString": uid(2), "$class": uid(3)},
                   {"NS.string": "Caption", "$class": uid(4)},
                   {"$classname": "NSMutableAttributedString"}, {"$classname": "NSMutableString"}]
        if "--styled" in sys.argv:
            objects[1]["NSAttributes"] = uid(5)
            objects.extend([
                {"NS.keys": [uid(6), uid(7), uid(8)], "NS.objects": [uid(9), uid(10), uid(11)], "$class": uid(12)},
                "NSFont", "NSColor", "Other", {"NSSize": 18.0, "NSName": uid(13), "$class": uid(14)},
                {"NSRGB": b"0.1 0.4 0.9\x00", "NSComponents": b"0.1 0.4 0.9 1", "$class": uid(15)},
                "Caption", {"$classname": "NSDictionary"}, "Helvetica", {"$classname": "NSFont"}, {"$classname": "NSColor"},
            ])
        archive = plistlib.dumps({
            "$archiver": "NSKeyedArchiver", "$version": 100000, "$top": {"root": uid(1)}, "$objects": objects,
        }, fmt=plistlib.FMT_BINARY)
        fields = {"stringNSCodingData": base64.b64encode(archive).decode()}
        db.execute("INSERT INTO document_layers VALUES (2, 'caption', NULL, 1, 2)")
        db.execute("INSERT INTO layer_info VALUES (2, 'text-stringData', ?)", (
            json.dumps({"version": 1, "versionSpecifiContainer": fields}).encode(),))
    if "--shape" in sys.argv:
        def record(**fields):
            return {"version": 1, "versionSpecifiContainer": fields}

        path = "3.2.0".encode("utf-16-le") + b"".join(
            op + struct.pack(">dd", x, y) for op, x, y in [(b"M", 0, 0), (b"L", 20, 0), (b"L", 0, 10)]
        ) + b"E"
        if "--compound" in sys.argv:
            path = "3.2.0".encode("utf-16-le") + b"".join(
                op + struct.pack(">dd", x, y) for op, x, y in [(b"M", 0, 0), (b"L", 20, 0), (b"L", 20, 10), (b"L", 0, 10)]
            ) + b"E" + b"M" + struct.pack(">dd", 7, 2) + b"L" + struct.pack(">dd", 7, 8)
            path += b"Q" + struct.pack(">dddd", 10, 9, 13, 8) + b"L" + struct.pack(">dd", 13, 2) + b"E"
        storage = record(bezierPath=record(dataFromCGPath=base64.b64encode(path).decode()))
        item = record(compositingMode=0, backingStorage=storage)
        wrapper = record(type="base", shapePathUnkeyedContainer=[item])
        shape = record(pathCodableWrappers=[wrapper], geometry=[1, {"S": [20, 10]}])
        fill = [1, {"E": 1, "fT": 0, "c": [1, {"c": [1, 0, 0, 1]}]}]
        if "--compound" in sys.argv:
            stops = [[1, [[1, 0, 0, 1], 0]], [1, [[0, 0, 1, 1], 1]]]
            fill[1].update({"fT": 1, "gSP": [-0.5, 0.5], "gEP": [1.5, 0.5], "g": [1, {"t": 0, "s": stops}]})
        db.execute("INSERT INTO document_layers VALUES (2, 'shape', NULL, 1, 3)")
        db.executemany("INSERT INTO layer_info VALUES (2, ?, ?)", [
            ("position", value(b"PTPt", struct.pack(">dd", 20, 15))),
            ("size", value(b"PTSz", struct.pack(">dd", 20, 10))),
            ("shape-shapeData", json.dumps(shape).encode()),
            ("styles-data", json.dumps([1, {"f": [fill]}]).encode()),
        ])
    db.commit()
    db.close()
    sys.stdout.buffer.write(file.read())
