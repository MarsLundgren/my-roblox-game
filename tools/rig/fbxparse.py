"""Binary FBX (7.x) reader that keeps every property's binary type.

Scalars and arrays come back as tagged tuples so fbxwrite can reproduce the
exact type codes:
  ('I16', v) ('I32', v) ('F32', v) ('raw', bytes)
  ('arr_f'|'arr_d'|'arr_i'|'arr_l'|'arr_b', list)
Doubles are Python floats, int64 are ints, bools are bools, strings are str.
"""
import struct
import zlib

_ARR = {'f': ('arr_f', 'f'), 'd': ('arr_d', 'd'), 'l': ('arr_l', 'q'), 'i': ('arr_i', 'i'), 'b': ('arr_b', '?')}


def _props(d, off, n):
    out = []
    for _ in range(n):
        t = chr(d[off])
        off += 1
        if t == 'Y':
            v = ('I16', struct.unpack_from('<h', d, off)[0]); off += 2
        elif t == 'C':
            v = d[off] != 0; off += 1
        elif t == 'I':
            v = ('I32', struct.unpack_from('<i', d, off)[0]); off += 4
        elif t == 'F':
            v = ('F32', struct.unpack_from('<f', d, off)[0]); off += 4
        elif t == 'D':
            v = struct.unpack_from('<d', d, off)[0]; off += 8
        elif t == 'L':
            v = struct.unpack_from('<q', d, off)[0]; off += 8
        elif t in _ARR:
            alen, enc, clen = struct.unpack_from('<III', d, off); off += 12
            raw = d[off:off + clen]; off += clen
            if enc == 1:
                raw = zlib.decompress(raw)
            tag, fmt = _ARR[t]
            v = (tag, list(struct.unpack('<%d%s' % (alen, fmt), raw[:alen * struct.calcsize(fmt)])))
        elif t == 'S':
            ln = struct.unpack_from('<I', d, off)[0]; off += 4
            v = d[off:off + ln].decode('utf-8', 'surrogateescape'); off += ln
        elif t == 'R':
            ln = struct.unpack_from('<I', d, off)[0]; off += 4
            v = ('raw', bytes(d[off:off + ln])); off += ln
        else:
            raise ValueError('bad property type %r at offset %d' % (t, off))
        out.append(v)
    return out


def _node(d, off):
    end, nprops, plen = struct.unpack_from('<III', d, off)
    off += 12
    if end == 0:
        return None, off
    nlen = d[off]
    off += 1
    name = d[off:off + nlen].decode('ascii')
    off += nlen
    props = _props(d, off, nprops)
    off += plen
    children = []
    while off < end:
        child, nxt = _node(d, off)
        off = nxt
        if child is None:
            break
        children.append(child)
    return {'name': name, 'props': props, 'children': children}, end


def parse(path):
    d = open(path, 'rb').read()
    if not d.startswith(b'Kaydara FBX Binary'):
        raise ValueError('not a binary FBX file')
    version = struct.unpack_from('<I', d, 23)[0]
    if version >= 7500:
        raise ValueError('FBX %d uses 64-bit offsets; only 7.4 and older are supported' % version)
    off = 27
    nodes = []
    while off < len(d) - 13:
        n, off = _node(d, off)
        if n is None:
            break
        nodes.append(n)
    return nodes


def val(p):
    """Unwrap a tagged property to its plain Python value."""
    if isinstance(p, tuple):
        return p[1]
    return p
