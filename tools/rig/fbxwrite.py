"""Binary FBX 7400 writer; the inverse of fbxparse (typed property tuples)."""
import struct, zlib

def _prop(v):
    if isinstance(v, bool):
        return b'C' + struct.pack('<?', v)
    if isinstance(v, tuple) and len(v) == 2 and v[0] == 'I32':
        return b'I' + struct.pack('<i', v[1])
    if isinstance(v, tuple) and len(v) == 2 and v[0] == 'I16':
        return b'Y' + struct.pack('<h', v[1])
    if isinstance(v, tuple) and len(v) == 2 and v[0] == 'F32':
        return b'F' + struct.pack('<f', v[1])
    if isinstance(v, tuple) and len(v) == 2 and v[0] == 'F64':
        return b'D' + struct.pack('<d', v[1])
    if isinstance(v, tuple) and len(v) == 2 and v[0] == 'raw':
        return b'R' + struct.pack('<I', len(v[1])) + v[1]
    if isinstance(v, tuple) and len(v) == 2 and v[0] in ('arr_d', 'arr_i', 'arr_f', 'arr_l', 'arr_b'):
        code = {'arr_d': ('d', 'd'), 'arr_i': ('i', 'i'), 'arr_f': ('f', 'f'), 'arr_l': ('l', 'q'), 'arr_b': ('b', '?')}[v[0]]
        data = struct.pack('<%d%s' % (len(v[1]), code[1]), *v[1])
        comp = zlib.compress(data)
        return code[0].encode() + struct.pack('<III', len(v[1]), 1, len(comp)) + comp
    if isinstance(v, int):
        return b'L' + struct.pack('<q', v)
    if isinstance(v, float):
        return b'D' + struct.pack('<d', v)
    if isinstance(v, str):
        b = v.encode('utf-8', 'surrogateescape')
        return b'S' + struct.pack('<I', len(b)) + b
    if isinstance(v, bytes):
        return b'S' + struct.pack('<I', len(v)) + v
    raise TypeError(repr(v)[:80])

def _node_bytes(node, offset):
    name = node['name'].encode('ascii')
    props = b''.join(_prop(p) for p in node['props'])
    header_len = 12 + 1 + len(name)
    start = offset
    body = bytearray()
    cur = start + header_len + len(props)
    children = node.get('children', [])
    for c in children:
        cb = _node_bytes(c, cur)
        body += cb
        cur += len(cb)
    if children or not node['props']:
        body += b'\x00' * 13
        cur += 13
    end = cur
    head = struct.pack('<III', end, len(node['props']), len(props)) + bytes([len(name)]) + name
    return head + props + bytes(body)

HEADER = b'Kaydara FBX Binary  \x00\x1a\x00' + struct.pack('<I', 7400)
FOOTER_ID = bytes([0xfa, 0xbc, 0xab, 0x09, 0xd0, 0xc8, 0xd4, 0x66, 0xb1, 0x76, 0xfb, 0x83, 0x1c, 0xf7, 0x26, 0x7e])
FOOTER_MAGIC = bytes([0xf8, 0x5a, 0x8c, 0x6a, 0xde, 0xf5, 0xd9, 0x7e, 0xec, 0xe9, 0x0c, 0xe3, 0x75, 0x8f, 0x29, 0x0b])

def write(path, nodes):
    out = bytearray(HEADER)
    for n in nodes:
        out += _node_bytes(n, len(out))
    out += b'\x00' * 13
    out += FOOTER_ID
    out += b'\x00' * 4
    pad = (16 - (len(out) % 16)) % 16
    if pad == 0:
        pad = 16
    out += b'\x00' * pad
    out += struct.pack('<I', 7400)
    out += b'\x00' * 120
    out += FOOTER_MAGIC
    open(path, 'wb').write(bytes(out))
