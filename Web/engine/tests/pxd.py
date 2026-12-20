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
    db.commit()
    db.close()
    sys.stdout.buffer.write(file.read())
