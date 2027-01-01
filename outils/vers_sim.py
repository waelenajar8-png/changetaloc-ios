# Passe une bibliothèque statique iPhone (arm64) en version « simulateur » : change la plateforme inscrite dans chaque fichier objet.
import struct, sys
from collections import Counter
src, dst = sys.argv[1:3]
d = bytearray(open(src, "rb").read()); c = Counter(); p = 8
while p + 60 <= len(d):
    size = int(d[p+48:p+58]); name = bytes(d[p:p+16]).decode().strip(); b = p + 60
    o = b + (int(name[3:]) if name.startswith("#1/") else 0)
    if struct.unpack_from("<I", d, o)[0] == 0xfeedfacf:
        n = struct.unpack_from("<I", d, o+16)[0]; q = o + 32; vu = False
        for _ in range(n):
            cmd, sz = struct.unpack_from("<II", d, q)
            if cmd == 0x32:
                c[f"build_version {struct.unpack_from('<I', d, q+8)[0]}"] += 1; struct.pack_into("<I", d, q+8, 7); vu = True
            elif cmd == 0x25: c["version_min"] += 1; struct.pack_into("<I", d, q, 0x2A); vu = True  # l’éditeur de liens suppose alors la bonne plateforme
            q += sz
        if not vu: c["sans version"] += 1
    else: c["autre"] += 1
    p = b + size + (size & 1)
open(dst, "wb").write(d); print(dict(c))
